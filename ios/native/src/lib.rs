//! LocaShift native library.
//!
//! * Re-exports the idevice FFI so the app links a single Rust static library.
//! * Adds a tiny WireGuard "loopback" endpoint. The official WireGuard app is
//!   pointed at 127.0.0.1:51820. Every IPv4 packet it sends us is reflected
//!   back with its source and destination swapped, so a connection from the
//!   phone to 10.7.0.1 arrives at the phone's own services. That is what lets
//!   LocaShift reach the iPhone's developer services without a computer.
//!   Nothing on this tunnel leaves the device.

pub use idevice_ffi;

mod keys;

use base64::Engine;
use boringtun::noise::{Tunn, TunnResult};
use boringtun::x25519::{PublicKey, StaticSecret};
use std::ffi::{c_char, c_int, CStr};
use std::net::{SocketAddr, UdpSocket};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

static RUNNING: Mutex<Option<Arc<AtomicBool>>> = Mutex::new(None);
/// Count of reflected packets, so the app can show that the tunnel is alive.
static PACKETS: AtomicU64 = AtomicU64::new(0);
/// Unix time (seconds) of the last packet received from WireGuard.
static LAST_SEEN: AtomicU64 = AtomicU64::new(0);

fn key32(b64: &str) -> Option<[u8; 32]> {
    let v = base64::engine::general_purpose::STANDARD.decode(b64.trim()).ok()?;
    v.try_into().ok()
}

fn now_secs() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn bind_with_retry(addr: SocketAddr) -> std::io::Result<UdpSocket> {
    let mut last_err = None;
    for _ in 0..40 {
        match UdpSocket::bind(addr) {
            Ok(s) => return Ok(s),
            Err(e) if e.kind() == std::io::ErrorKind::AddrInUse => {
                last_err = Some(e);
                std::thread::sleep(Duration::from_millis(50));
            }
            Err(e) => return Err(e),
        }
    }
    Err(last_err.unwrap_or_else(|| std::io::Error::other("bind failed")))
}

/// Start the loopback on `bind_addr` (for example "127.0.0.1:51820").
/// Returns 0 when running (or already running), a negative number on failure.
///
/// # Safety
/// `bind_addr` must be a valid NUL-terminated C string.
#[no_mangle]
pub unsafe extern "C" fn lsloop_start(bind_addr: *const c_char) -> c_int {
    if bind_addr.is_null() {
        return -1;
    }
    let addr: SocketAddr = match CStr::from_ptr(bind_addr)
        .to_str()
        .ok()
        .and_then(|s| s.parse().ok())
    {
        Some(a) => a,
        None => return -2,
    };

    let mut running = match RUNNING.lock() {
        Ok(g) => g,
        Err(p) => p.into_inner(),
    };
    if let Some(flag) = running.as_ref() {
        if flag.load(Ordering::SeqCst) {
            return 0;
        }
    }

    let (secret, peer) = match (key32(keys::SERVER_PRIVATE), key32(keys::CLIENT_PUBLIC)) {
        (Some(s), Some(p)) => (s, p),
        _ => return -4,
    };
    let tunn = match Tunn::new(
        StaticSecret::from(secret),
        PublicKey::from(peer),
        None,
        None,
        0,
        None,
    ) {
        Ok(t) => t,
        Err(_) => return -5,
    };
    let socket = match bind_with_retry(addr) {
        Ok(s) => s,
        Err(_) => return -3,
    };

    let flag = Arc::new(AtomicBool::new(true));
    let thread_flag = flag.clone();
    let spawned = std::thread::Builder::new()
        .name("locashift-loopback".into())
        .spawn(move || run(socket, tunn, thread_flag));
    match spawned {
        Ok(_) => {
            *running = Some(flag);
            0
        }
        Err(_) => -6,
    }
}

/// Stop the loopback. Safe to call when it is not running.
#[no_mangle]
pub extern "C" fn lsloop_stop() {
    let mut running = match RUNNING.lock() {
        Ok(g) => g,
        Err(p) => p.into_inner(),
    };
    if let Some(flag) = running.take() {
        flag.store(false, Ordering::SeqCst);
    }
}

/// Number of packets reflected since launch.
#[no_mangle]
pub extern "C" fn lsloop_packet_count() -> u64 {
    PACKETS.load(Ordering::Relaxed)
}

/// Seconds since WireGuard last sent anything, or -1 if it never has.
#[no_mangle]
pub extern "C" fn lsloop_seconds_since_peer() -> i64 {
    let last = LAST_SEEN.load(Ordering::Relaxed);
    if last == 0 {
        return -1;
    }
    now_secs().saturating_sub(last) as i64
}

fn send(socket: &UdpSocket, to: SocketAddr, data: &[u8]) {
    let _ = socket.send_to(data, to);
}

fn run(socket: UdpSocket, mut tunn: Tunn, flag: Arc<AtomicBool>) {
    let _ = socket.set_read_timeout(Some(Duration::from_millis(200)));
    let mut rx = vec![0u8; 65_535];
    let mut out = vec![0u8; 65_535 + 256];
    let mut out2 = vec![0u8; 65_535 + 256];
    let mut peer: Option<SocketAddr> = None;
    let mut last_timers = Instant::now();

    while flag.load(Ordering::Relaxed) {
        match socket.recv_from(&mut rx) {
            Ok((n, from)) => {
                peer = Some(from);
                LAST_SEEN.store(now_secs(), Ordering::Relaxed);
                match tunn.decapsulate(Some(from.ip()), &rx[..n], &mut out) {
                    TunnResult::WriteToNetwork(b) => {
                        send(&socket, from, b);
                        // Flush anything queued behind the handshake.
                        loop {
                            match tunn.decapsulate(None, &[], &mut out) {
                                TunnResult::WriteToNetwork(b) => send(&socket, from, b),
                                _ => break,
                            }
                        }
                    }
                    TunnResult::WriteToTunnelV4(packet, _) => {
                        if packet.len() >= 20 {
                            // Swap IPv4 source (12..16) and destination (16..20).
                            // Checksums stay valid: the one's-complement sums
                            // don't depend on the order of the two addresses.
                            for i in 12..16 {
                                packet.swap(i, i + 4);
                            }
                            if let TunnResult::WriteToNetwork(b) = tunn.encapsulate(packet, &mut out2) {
                                send(&socket, from, b);
                                PACKETS.fetch_add(1, Ordering::Relaxed);
                            }
                        }
                    }
                    _ => {}
                }
            }
            Err(e) => match e.kind() {
                std::io::ErrorKind::WouldBlock
                | std::io::ErrorKind::TimedOut
                | std::io::ErrorKind::Interrupted => {}
                _ => std::thread::sleep(Duration::from_millis(100)),
            },
        }

        if last_timers.elapsed() >= Duration::from_millis(500) {
            last_timers = Instant::now();
            if let Some(p) = peer {
                if let TunnResult::WriteToNetwork(b) = tunn.update_timers(&mut out) {
                    send(&socket, p, b);
                }
            }
        }
    }
}
