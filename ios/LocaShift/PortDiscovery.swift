import Darwin
import Foundation
import Network
import idevice

/// Resolve Bonjour records without making a TCP connection to any advertised host.
/// Only the configured device address is ever passed to the TCP check or idevice.
final class PortDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var services = [NetService]()
    private var advertised = Set<UInt16>()
    private var local = Set<UInt16>()
    private var finished = false
    private let addresses = localAddresses()

    // Runs on DeviceLink.queue, never the main thread.
    func find(settings: LinkSettings, cached: UInt16?, failed: Set<UInt16>,
              request: LinkRequest) throws -> UInt16 {
        if let port = settings.port { return port }
        if let cached, failed.isEmpty { return cached }
        browser.delegate = self
        browser.searchForServices(ofType: "_remotepairing._tcp.", inDomain: "local.")
        defer {
            browser.stop()
            browser.delegate = nil
            for service in services { service.delegate = nil; service.stop() }
        }
        let deadline = Date().addingTimeInterval(failed.isEmpty ? 2 : 4)
        while !finished && local.isEmpty && deadline.timeIntervalSinceNow > 0 {
            try request.check()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return settings.candidate(cached: cached, local: local, advertised: advertised, failed: failed)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        finished = true
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 3)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let port = UInt16(exactly: sender.port), port != 0 else { return }
        advertised.insert(port)
        for data in sender.addresses ?? [] {
            let host = data.withUnsafeBytes { buffer -> String? in
                guard buffer.count >= MemoryLayout<sockaddr>.size,
                      let ptr = buffer.baseAddress?.assumingMemoryBound(to: sockaddr.self),
                      Int(ptr.pointee.sa_len) <= buffer.count else { return nil }
                return Self.numeric(ptr)
            }
            if let host, addresses.contains(host) { local.insert(port) }
        }
    }

    private static func numeric(_ addr: UnsafePointer<sockaddr>) -> String? {
        guard [AF_INET, AF_INET6].contains(Int32(addr.pointee.sa_family)) else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                          nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return String(cString: host)
    }

    private static func localAddresses() -> Set<String> {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var hosts = Set<String>()
        var cursor = first
        while let node = cursor {
            if let addr = node.pointee.ifa_addr, let host = numeric(addr) { hosts.insert(host) }
            cursor = node.pointee.ifa_next
        }
        return hosts
    }
}

/// A bounded check for the one selected service before entering the blocking native call.
enum TunnelCheck {
    static func verify(address: String, port: UInt16, request: LinkRequest) throws {
        guard let endpoint = NWEndpoint.Port(rawValue: port), port != 0 else {
            throw LinkFailure.configuration("Choose a port from 1 to 65535, or 0 for automatic.")
        }
        let count = lsloop_packet_count()
        let connection = NWConnection(host: NWEndpoint.Host(address), port: endpoint, using: .tcp)
        let queue = DispatchQueue(label: "com.locashift.readiness")
        let done = DispatchSemaphore(value: 0)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: done.signal()
            default: break
            }
        }
        connection.start(queue: queue)
        defer { connection.cancel() }
        for _ in 0..<30 {
            try request.check()
            if done.wait(timeout: .now() + .milliseconds(100)) == .success { break }
        }
        // A received UDP datagram alone is not evidence of a functional tunnel.
        guard lsloop_packet_count() > count else {
            throw LinkFailure.transient("No traffic through LocaShift. Check WireGuard and allow Local Network access in Settings.")
        }
        guard case .ready = connection.state else {
            throw LinkFailure.transient("Pairing service unavailable on port \(port). Check Developer Mode and the pairing port.")
        }
    }
}
