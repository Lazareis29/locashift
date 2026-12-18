import CoreLocation
import Darwin
import Foundation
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
        // Validate the candidate before replacing an existing pairing file.
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".plist")
        defer { try? FileManager.default.removeItem(at: temp) }
        try data.write(to: temp, options: .atomic)
        var record: OpaquePointer?
        if let err = rp_pairing_file_read(temp.path, &record) {
            idevice_error_free(err)
            throw LinkFailure.configuration("Choose a remote pairing file exported for this iPhone.")
        }
        guard let record else { throw LinkFailure.configuration("Empty pairing file.") }
        rp_pairing_file_free(record)
        try data.write(to: url, options: .atomic)
    }

    static func remove() throws { try FileManager.default.removeItem(at: url) }
}

/// Talks to this iPhone's own developer services (through the WireGuard loopback) to set a simulated location.
/// The same mechanism Xcode uses for "Simulate Location". All calls must run on `queue`.
final class DeviceLink: @unchecked Sendable {
    static let shared = DeviceLink()

    let queue = DispatchQueue(label: "com.locashift.device", qos: .userInitiated)

    private var adapter: OpaquePointer?
    private var handshake: OpaquePointer?
    private var remoteServer: OpaquePointer?
    private var simulation: OpaquePointer?

    private var sessionSettings: LinkSettings?
    private var sessionPort: UInt16?
    private var needsClear = false

    /// A nil target is a real startup check. It opens the service without moving the phone.
    func perform(target: CLLocationCoordinate2D?, settings: LinkSettings, request: LinkRequest,
                 progress: (String) -> Void) throws -> UInt16 {
        dispatchPrecondition(condition: .onQueue(queue))
        var failed = Set<UInt16>()
        if target == nil || settings != sessionSettings { disconnect() }
        return try request.run(progress: progress) { attempt in
            if self.simulation == nil {
                let label = attempt == 0 ? "" : "Retry \(attempt + 1)/3 · "
                try self.open(settings, request: request, failed: &failed) { progress(label + $0) }
            }
            guard let sim = self.simulation, let port = self.sessionPort else {
                self.disconnect()
                throw LinkFailure.transient("The location service did not open.")
            }
            try request.check()
            if let target {
                self.needsClear = true
                if let err = location_simulation_set(sim, target.latitude, target.longitude) {
                    let code = Self.code(err)
                    self.disconnect()
                    throw LinkFailure.transient("Location update failed (\(code)). Check the tunnel.")
                }
            }
            return port
        }
    }

    /// Always serialize clear after any send that has already entered the native library.
    func clear() throws {
        dispatchPrecondition(condition: .onQueue(queue))
        defer { disconnect() }
        guard needsClear else { return }
        if simulation == nil {
            var failed = Set<UInt16>()
            try open(.load(), request: LinkRequest(), failed: &failed, progress: { _ in })
        }
        guard let sim = simulation else { throw LinkFailure.transient("Location service unavailable.") }
        if let err = location_simulation_clear(sim) {
            throw LinkFailure.transient("Clear failed (\(Self.code(err))).")
        }
        needsClear = false
    }

    private func open(_ settings: LinkSettings, request: LinkRequest, failed: inout Set<UInt16>,
                      progress: (String) -> Void) throws {
        let path = PairingStore.url.path
        guard PairingStore.exists else {
            throw LinkFailure.configuration("Import this iPhone’s pairing file in Setup.")
        }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        guard settings.deviceIP.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 else {
            throw LinkFailure.configuration("Invalid iPhone address. The default is 10.7.0.1.")
        }
        var pairing: OpaquePointer?
        if let err = rp_pairing_file_read(path, &pairing) {
            throw LinkFailure.configuration("Cannot read the pairing file (\(Self.code(err))). Import this iPhone’s remote pairing file.")
        }
        guard let pairing else { throw LinkFailure.configuration("Pairing file is empty.") }
        defer { rp_pairing_file_free(pairing) }
        guard Loopback.start() else {
            throw LinkFailure.transient("Couldn’t start the local WireGuard endpoint. Close other local tunnels and retry.")
        }
        progress("Finding the pairing service…")
        let port = try PortDiscovery().find(settings: settings, cached: settings.cachedPort(),
                                            failed: failed, request: request)
        addr.sin_port = port.bigEndian
        try request.check()
        progress("Checking the tunnel on port \(port)…")
        do {
            try TunnelCheck.verify(address: settings.deviceIP, port: port, request: request)
        } catch {
            failed.insert(port)
            throw error
        }
        try request.check()
        progress("Pairing on port \(port)…")
        var newAdapter: OpaquePointer?
        var newHandshake: OpaquePointer?
        let tunnelErr = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                tunnel_create_rppairing(sa, socklen_t(MemoryLayout<sockaddr_in>.size),
                                        "LocaShift", pairing, nil, nil, &newAdapter, &newHandshake)
            }
        }
        if let tunnelErr {
            failed.insert(port)
            throw LinkFailure.transient("Pairing failed on port \(port) (\(Self.code(tunnelErr))). Check Developer Mode and the pairing file.")
        }
        adapter = newAdapter
        handshake = newHandshake
        var completed = false
        defer { if !completed { disconnect() } }
        guard adapter != nil, handshake != nil else { throw LinkFailure.transient("Incomplete pairing session.") }

        // Keep the last good file if saving updated pairing material fails.
        let temporary = PairingStore.url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: temporary) }
        if let err = rp_pairing_file_write(pairing, temporary.path) {
            throw LinkFailure.configuration("Couldn’t save pairing changes (\(Self.code(err))). Check available storage.")
        }
        guard rename(temporary.path, path) == 0 else {
            throw LinkFailure.configuration("Couldn’t replace the pairing file. Check available storage.")
        }
        try request.check()
        progress("Opening developer services…")
        var server: OpaquePointer?
        if let err = remote_server_connect_rsd(adapter, handshake, &server) {
            throw LinkFailure.transient("Developer services unavailable (\(Self.code(err))). Check Developer Mode.")
        }
        remoteServer = server
        guard remoteServer != nil else { throw LinkFailure.transient("Missing developer service connection.") }
        try request.check()
        var sim: OpaquePointer?
        if let err = location_simulation_new(remoteServer, &sim) {
            throw LinkFailure.transient("Location service unavailable (\(Self.code(err))). Check Developer Mode.")
        }
        guard let sim else { throw LinkFailure.transient("Location service did not respond.") }
        simulation = sim
        sessionPort = port
        sessionSettings = settings
        settings.remember(port)
        completed = true
    }

    func disconnect() {
        dispatchPrecondition(condition: .onQueue(queue))
        if let simulation { location_simulation_free(simulation) }
        simulation = nil
        if let remoteServer { remote_server_free(remoteServer) }
        remoteServer = nil
        if let handshake { rsd_handshake_free(handshake) }
        handshake = nil
        if let adapter { adapter_free(adapter) }
        adapter = nil
        sessionSettings = nil
        sessionPort = nil
    }

    // Native errors may contain device identifiers. Keep only the numeric code.
    private static func code(_ err: UnsafeMutablePointer<IdeviceFfiError>) -> String {
        defer { idevice_error_free(err) }
        return "code \(err.pointee.code)"
    }
}
