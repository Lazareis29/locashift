import Combine
import CoreLocation
import Foundation
import Network

/// Real-drive mode: looks up the posted limit of the road actually being
/// travelled and streams it to the patch inside Life360, which caps the
/// reported speed there. Position, accuracy and direction stay untouched.
@MainActor
final class LimitFeed: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var limitMPH: Int?
    @Published private(set) var status = ""

    private let manager = CLLocationManager()
    private let box = Box()
    private var conn: NWConnection?
    private var timer: Timer?
    private var lastLookup = Date.distantPast
    private var lastPoint: CLLocationCoordinate2D?

    private static let fallbackMPH = 30

    func start() {
        guard !running else { return }
        running = true
        status = "Starting…"
        box.onFix = { [weak self] fix in
            Task { @MainActor in self?.consider(fix) }
        }
        manager.delegate = box
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.allowsBackgroundLocationUpdates = true
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
        if manager.authorizationStatus == .notDetermined { manager.requestAlwaysAuthorization() }
        manager.startUpdatingLocation()

        connect()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.push() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        guard running else { return }
        running = false
        timer?.invalidate(); timer = nil
        manager.stopUpdatingLocation()
        send(mode: "off", limit: nil)
        conn?.cancel(); conn = nil
        limitMPH = nil
        status = "Stopped"
    }

    // MARK: feed

    private func connect() {
        guard running, conn == nil else { return }
        let c = NWConnection(host: "127.0.0.1", port: 54321, using: .tcp)
        conn = c
        c.stateUpdateHandler = { [weak self] s in
            Task { @MainActor in
                guard let self, self.running else { return }
                switch s {
                case .ready: self.status = "Patch connected"
                case .failed, .cancelled: self.conn = nil
                default: break
                }
            }
        }
        c.start(queue: .main)
    }

    private func send(mode: String, limit: Double?) {
        var s = "{\"mode\":\"\(mode)\""
        if let limit { s += String(format: ",\"limit\":%.2f", limit) }
        s += "}\n"
        guard let d = s.data(using: .utf8) else { return }
        if conn == nil { connect() }
        conn?.send(content: d, completion: .idempotent)
    }

    private func push() {
        guard running else { return }
        if conn == nil { connect() }
        send(mode: "limit", limit: Double(limitMPH ?? Self.fallbackMPH) * 0.44704)
    }

    // MARK: limits

    private func consider(_ fix: CLLocation) {
        guard running else { return }
        let p = fix.coordinate
        let moved = lastPoint.map { Self.metres($0, p) } ?? .greatestFiniteMagnitude
        guard moved > 25 || Date().timeIntervalSince(lastLookup) > 8 else { return }
        lastPoint = p
        lastLookup = Date()
        Task { await lookup(p) }
    }

    private func lookup(_ p: CLLocationCoordinate2D) async {
        let kph = await Self.locate(p)
        guard running else { return }
        if let kph, (5...200).contains(kph) {
            let mph = Int((kph / 1.609344).rounded())
            limitMPH = mph
            status = "Limit \(mph) mph"
        } else if limitMPH == nil {
            limitMPH = Self.fallbackMPH
            status = "No road data · \(Self.fallbackMPH) mph"
        }
    }

    private static func locate(_ p: CLLocationCoordinate2D) async -> Double? {
        var r = URLRequest(url: URL(string: "https://valhalla1.openstreetmap.de/locate")!)
        r.httpMethod = "POST"
        r.timeoutInterval = 8
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("LocaShift-iOS", forHTTPHeaderField: "User-Agent")
        let body: [String: Any] = [
            "locations": [["lat": p.latitude, "lon": p.longitude]],
            "costing": "auto",
            "verbose": true,
        ]
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (d, resp) = try? await URLSession.shared.data(for: r),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let edges = j["edges"] as? [[String: Any]] else { return nil }
        for e in edges.prefix(2) {
            if let info = e["edge_info"] as? [String: Any],
               let lim = (info["speed_limit"] as? NSNumber)?.doubleValue, lim > 0 { return lim }
        }
        return nil
    }

    private static func metres(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let r = Double.pi / 180
        let dLat = (b.latitude - a.latitude) * r
        let dLon = (b.longitude - a.longitude) * r
        let h = sin(dLat / 2) * sin(dLat / 2)
            + cos(a.latitude * r) * cos(b.latitude * r) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * 6_371_000 * asin(sqrt(h))
    }
}

final class Box: NSObject, CLLocationManagerDelegate {
    var onFix: ((CLLocation) -> Void)?
    func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        if let f = l.last { onFix?(f) }
    }
    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        if m.authorizationStatus == .authorizedAlways || m.authorizationStatus == .authorizedWhenInUse {
            m.startUpdatingLocation()
        }
    }
}
