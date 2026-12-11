import CoreLocation
import Darwin
import Foundation
import Network
import idevice

/// Where the pairing file lives inside the app's Documents folder.
enum PairingStore {
    static let fileName = "pairingFile.plist"

    static var url: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(fileName)
    }

    static var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Copies a picked file (from the Files app) into place.
    static func importFile(from source: URL) throws {
        let accessing = source.startAccessingSecurityScopedResource()
        defer { if accessing { source.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: source)
        try data.write(to: url, options: .atomic)
    }

    static func remove() { try? FileManager.default.removeItem(at: url) }
}

/// Connection settings the user can change in Setup.
struct LinkSettings {
    /// The WireGuard tunnel's address for "this iPhone".
    var deviceIP: String = "10.7.0.1"
    /// Leave nil to auto-detect.
    var port: UInt16? = nil

    static func load() -> LinkSettings {
        let d = UserDefaults.standard
        var s = LinkSettings()
        if let ip = d.string(forKey: "deviceIP"), !ip.isEmpty { s.deviceIP = ip }
        let p = d.integer(forKey: "pairingPort")
        if p > 0 && p < 65536 { s.port = UInt16(p) }
        return s
    }
}

enum LinkError: LocalizedError {
    case noPairingFile
    case badAddress(String)
    case step(String, String)

    var errorDescription: String? {
        switch self {
        case .noPairingFile:
            return "No pairing file yet. Open Setup and import your pairing file."
        case .badAddress(let ip):
            return "\"\(ip)\" isn't a valid IP address. The default is 10.7.0.1."
        case .step(let step, let message):
            return "\(step) failed: \(message). Check that the LocaShift tunnel is ON in the WireGuard app and the pairing file is for this iPhone."
        }
    }
}

/// Talks to this iPhone's own developer services (through the WireGuard loopback) to set a simulated location.
/// The same mechanism Xcode uses for "Simulate Location". All calls must run on `queue`.
final class DeviceLink {
    static let shared = DeviceLink()

    let queue = DispatchQueue(label: "com.locashift.device", qos: .userInitiated)

    private var adapter: OpaquePointer?
    private var handshake: OpaquePointer?
    private var remoteServer: OpaquePointer?
    private var simulation: OpaquePointer?

    /// Sets the simulated location, connecting first if needed. Call on `queue`.
    func set(_ c: CLLocationCoordinate2D, settings: LinkSettings) throws {
        if let simulation {
            if let err = location_simulation_set(simulation, c.latitude, c.longitude) {
                idevice_error_free(err)
                cleanup() // connection dropped; reconnect below
            } else {
                return
            }
        }
        try connect(settings)
        if let err = location_simulation_set(simulation, c.latitude, c.longitude) {
            let msg = Self.message(err)
            cleanup()
            throw LinkError.step("Setting the location", msg)
        }
    }

    /// Connects and disconnects without changing the location. Call on `queue`.
    func testConnection(settings: LinkSettings) throws {
        let wasConnected = simulation != nil
        if !wasConnected {
            try connect(settings)
            cleanup()
        }
    }

    /// Stops the simulated location (back to real GPS). Call on `queue`.
    func clear() {
        if let simulation, let err = location_simulation_clear(simulation) {
            idevice_error_free(err)
        }
        cleanup()
    }

    private func connect(_ s: LinkSettings) throws {
        cleanup()
        Loopback.start()
        let path = PairingStore.url.path
        guard FileManager.default.fileExists(atPath: path) else { throw LinkError.noPairingFile }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        let port = s.port ?? PortResolver.resolve()
        addr.sin_port = in_port_t(port).bigEndian
        let ok = s.deviceIP.withCString { inet_pton(AF_INET, $0, &addr.sin_addr) }
        guard ok == 1 else { throw LinkError.badAddress(s.deviceIP) }

        var pairing: OpaquePointer?
        if let err = rp_pairing_file_read(path, &pairing) {
            throw LinkError.step("Reading the pairing file", Self.message(err))
        }
        guard let pairing else { throw LinkError.step("Reading the pairing file", "empty file") }
        defer { rp_pairing_file_free(pairing) }

        var newAdapter: OpaquePointer?
        var newHandshake: OpaquePointer?
        let tunnelErr = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                tunnel_create_rppairing(
                    sa,
                    socklen_t(MemoryLayout<sockaddr_in>.size),
                    "LocaShift",
                    pairing,
                    nil,
                    nil,
                    &newAdapter,
                    &newHandshake
                )
            }
        }
        if let tunnelErr {
            throw LinkError.step("Connecting to the iPhone (port \(port))", Self.message(tunnelErr))
        }
        adapter = newAdapter
        handshake = newHandshake

        // The library may refresh the pairing keys during connection; save them back.
        if let err = rp_pairing_file_write(pairing, path) { idevice_error_free(err) }

        var server: OpaquePointer?
        if let err = remote_server_connect_rsd(adapter, handshake, &server) {
            let msg = Self.message(err)
            cleanup()
            throw LinkError.step("Opening developer services", msg)
        }
        remoteServer = server

        var sim: OpaquePointer?
        if let err = location_simulation_new(remoteServer, &sim) {
            let msg = Self.message(err)
            cleanup()
            throw LinkError.step("Starting location simulation", msg)
        }
        simulation = sim
    }

    private func cleanup() {
        if let simulation { location_simulation_free(simulation) }
        simulation = nil
        if let remoteServer { remote_server_free(remoteServer) }
        remoteServer = nil
        if let handshake { rsd_handshake_free(handshake) }
        handshake = nil
        if let adapter { adapter_free(adapter) }
        adapter = nil
    }

    private static func message(_ err: UnsafeMutablePointer<IdeviceFfiError>) -> String {
        defer { idevice_error_free(err) }
        let code = err.pointee.code
        if let m = err.pointee.message {
            return "\(String(cString: m)) (code \(code))"
        }
        return "error code \(code)"
    }
}

/// Finds the port this iPhone's "remote pairing" service listens on, via Bonjour.
/// Falls back to 49152, the usual port.
final class PortResolver {
    static let fallback: UInt16 = 49152

    private let queue = DispatchQueue(label: "com.locashift.portresolver")
    private let done = DispatchSemaphore(value: 0)
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var port: UInt16?
    private var finished = false

    /// Blocking; call off the main thread.
    static func resolve(timeout: TimeInterval = 4) -> UInt16 {
        let r = PortResolver()
        r.queue.async { r.start() }
        _ = r.done.wait(timeout: .now() + timeout)
        return r.queue.sync {
            r.stop()
            return r.port ?? fallback
        }
    }

    private func start() {
        let b = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: nil), using: .tcp)
        browser = b
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, self.connection == nil, let first = results.first else { return }
            self.probe(first.endpoint)
        }
        b.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.finish() }
        }
        b.start(queue: queue)
    }

    private func probe(_ endpoint: NWEndpoint) {
        let c = NWConnection(to: endpoint, using: .tcp)
        connection = c
        c.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if case .hostPort(_, let p) = c.currentPath?.remoteEndpoint {
                    self.port = p.rawValue
                }
                self.finish()
            case .failed, .cancelled:
                self.finish()
            default:
                break
            }
        }
        c.start(queue: queue)
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        done.signal()
    }

    private func stop() {
        browser?.cancel()
        connection?.cancel()
        browser = nil
        connection = nil
    }
}
