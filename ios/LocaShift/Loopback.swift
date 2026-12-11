import Foundation
import idevice

/// LocaShift's built-in WireGuard endpoint. The official WireGuard app sends
/// this iPhone's tunnel traffic to 127.0.0.1:51820, where LocaShift reflects it
/// back so connections to 10.7.0.1 reach the iPhone's own services.
enum Loopback {
    static let bindAddress = "127.0.0.1:51820"

    /// Start the endpoint (safe to call many times). Returns false on failure.
    @discardableResult
    static func start() -> Bool {
        bindAddress.withCString { lsloop_start($0) } == 0
    }

    /// True when WireGuard has talked to LocaShift in the last 60 seconds.
    static var wireGuardSeen: Bool {
        let s = lsloop_seconds_since_peer()
        return s >= 0 && s < 60
    }

    /// The tunnel to add to the WireGuard app. It never leaves this iPhone.
    static let wireGuardConfig = """
    [Interface]
    PrivateKey = cIgsLdpWRgqomyo/LEK+7/Ltqs5OyKpUw4EAZu/3W1o=
    Address = 10.7.0.10/24

    [Peer]
    PublicKey = 9Rj2kYzt1xFuA+TJdrZndEVkzpTlU8q6f0zs2jBJhUA=
    AllowedIPs = 10.7.0.0/24
    Endpoint = 127.0.0.1:51820
    PersistentKeepalive = 25
    """

    /// Writes LocaShift.conf into the app's Documents folder (visible in Files)
    /// and returns its URL, for sharing to WireGuard.
    static func writeConfigFile() throws -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = dir.appendingPathComponent("LocaShift.conf")
        try wireGuardConfig.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
