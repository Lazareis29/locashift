import Foundation
import CoreLocation

enum PairingStore { static let exists = true }

final class DeviceLink: @unchecked Sendable {
    static let shared = DeviceLink()
    let queue = DispatchQueue(label: "test.slow")
    var points: [CLLocationCoordinate2D] = []
    var lag = 0.0
    func perform(target: CLLocationCoordinate2D?, settings: LinkSettings, request: LinkRequest,
                 progress: (String) -> Void) throws -> UInt16 {
        Thread.sleep(forTimeInterval: lag)
        try request.check()
        if let target { points.append(target) }
        return 1234
    }
    func clear() throws {}
    func disconnect() {}
}

@main
struct DeliveryTests {
    @MainActor static func main() {
        let mock = DeviceLink.shared
        let e = SpoofEngine()
        let a = CLLocationCoordinate2D(latitude: 41, longitude: -74)
        let dest = Geo.move(a, bearing: 0, meters: 5000)
        func run(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        e.teleport(to: a)
        run(0.3)
        precondition(e.connected)
        e.travelMode = .drive
        e.selectSpeed(45)
        e.travel(along: [a, dest], averageSpeed: nil)
        run(2.15)
        let sent = mock.queue.sync { mock.points }
        precondition(sent.count >= 8 && sent.count <= 11)
        let distance = Geo.distance(a, sent.last!)
        precondition((34...46).contains(distance))
        precondition((3.4...4.6).contains(e.delivery.rate() ?? 0))
        print("PASS 45 mph, 2 seconds of quarter-second updates, meters", distance)
        e.togglePause()
        let held = e.position!
        run(1.1)
        precondition(Geo.distance(held, e.position!) == 0)
        mock.queue.sync { mock.lag = 0.3 }
        e.togglePause()
        run(2.15)
        let afterLag = Geo.distance(held, e.position!)
        precondition((31...46).contains(afterLag))
        print("PASS paused clock and 300 ms transport latency, meters after resume", afterLag)
        e.smoothMovement = false
        run(1.5)
        e.stop()
        run(0.5)
        precondition(!e.isActive && !e.stopping && !e.clearPending)
        precondition(e.delivery.rate() == nil)
        print("PASS standard interval and clean STOP")
    }
}
