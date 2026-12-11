// LocaShift on-device WireGuard loopback (see ios/native/src/lib.rs).
#ifndef LSLOOP_H
#define LSLOOP_H
#include <stdint.h>

/// Start listening for the WireGuard app on bind_addr, e.g. "127.0.0.1:51820".
/// Returns 0 when running (or already running), negative on failure.
int lsloop_start(const char *bind_addr);
/// Stop the loopback.
void lsloop_stop(void);
/// Packets reflected since launch.
uint64_t lsloop_packet_count(void);
/// Seconds since WireGuard last sent anything, or -1 if never.
int64_t lsloop_seconds_since_peer(void);

#endif
