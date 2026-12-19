import Foundation
import CoreLocation

// Stand-ins for this macOS test only. Nothing connects to a device.
enum PairingStore { static let exists = true }
final class DeviceLink: @unchecked Sendable {
    static let shared = DeviceLink()
    let queue = DispatchQueue(label: "com.locashift.tests")
    func clear() throws {}
    func disconnect() {}
    func perform(target: CLLocationCoordinate2D?, settings: LinkSettings, request: LinkRequest,
                 progress: (String) -> Void) throws -> UInt16 { return 1234 }
}

@main
struct RouteSpeedTests {
    @MainActor static func main() {
        checkPacing()
        checkReadback()
        let e = SpoofEngine()
        e.realistic = false
        let origin = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let destination = Geo.move(origin, bearing: 0, meters: 2000)
        e.travelMode = .drive
        e.teleport(to: origin)
        e.travel(along: [origin, destination], averageSpeed: nil, speeds: [10], posted: [true])
        e.step(1)
        precondition(e.currentSpeed == 2.5 && e.currentLimit == 10 && e.currentLimitPosted)
        e.realistic = true
        for mph in [25,45,65,1,80] {
            let start = e.position!
            e.selectSpeed(mph)
            e.step(1)
            precondition(abs(Geo.distance(start, e.position!) - Double(mph) * 0.44704) < 0.001)
            precondition(e.currentLimit == nil)
        }
        print("PASS automatic road speed and live manual speeds")
        let pausedAt = e.position!
        let remaining = e.remainingRoute.count
        e.togglePause()
        e.setJoystick(bearing: 90, magnitude: 1)
        e.selectSpeed(45)
        e.step(500)
        precondition(e.currentSpeed == 0 && e.mode == .travel && e.paused)
        precondition(Geo.distance(pausedAt, e.position!) == 0 && remaining == e.remainingRoute.count)
        e.togglePause()
        e.step(1)
        precondition(abs(Geo.distance(pausedAt, e.position!) - 20.1168) < 0.001)
        e.selectSpeed(nil)
        e.step(1)
        precondition(e.currentLimit == 10 && e.currentSpeed <= 10)
        print("PASS pause, resume at changed speed and automatic recovery")
        e.travelMode = .walk
        precondition(e.manualMPH == nil)
        e.selectSpeed(70)
        precondition(e.manualMPH == 8)
        e.travelMode = .bike
        e.selectSpeed(12)
        e.setJoystick(bearing: 90, magnitude: 0.5)
        e.step(1)
        precondition(abs(e.currentSpeed - 6 * 0.44704) < 0.001)
        e.travelMode = .drive
        precondition(e.manualMPH == nil && e.selectedMPH == 45)
        e.selectSpeed(65)
        e.travel(along: [e.position!, Geo.move(e.position!, bearing: 90, meters: 5)], averageSpeed: nil)
        e.step(1)
        precondition(e.mode == .hold && e.currentSpeed == 0 && e.remainingRoute.isEmpty)
        e.travel(along: [destination], averageSpeed: nil)
        e.togglePause()
        e.stop()
        precondition(!e.paused && !e.isActive && e.remainingRoute.isEmpty)
        print("PASS profiles, joystick scaling, arrival and STOP while paused")
    }

    static func checkPacing() {
        var clock = PlaybackClock()
        var delivery = DeliveryWindow()
        let dt = PlaybackClock.smoothInterval
        clock.reset(at: 100)
        var total = 0.0
        for i in 1...40 {
            let now = 100 + dt * Double(i)
            let ready = i % 4 != 3
            if let elapsed = clock.consume(at: now, ready: ready, interval: dt) {
                precondition(ready)
                total += elapsed
                delivery.record(at: now)
            } else { precondition(!ready) }
        }
        precondition(abs(total - 10) < 0.000001)
        precondition(delivery.rate(at: 110) == 3)
        precondition(delivery.rate(at: 116) == nil)
        precondition(clock.consume(at: 160, ready: true, interval: dt) == dt)
        clock.reset(at: 200)
        precondition(clock.consume(at: 201, ready: false, interval: 1) == nil)
        precondition(clock.consume(at: 202, ready: true, interval: 1) == 2)
        print("PASS delayed sends, long stalls, cadence and stale measurements")
    }

    static func checkReadback() {
        var sample = SpeedSample()
        let start = Date(timeIntervalSince1970: 100)
        let origin = CLLocationCoordinate2D(latitude: 30, longitude: -80)
        func feed(_ time: Double, _ meters: Double, _ speed: Double, age: Double = 0) {
            let stamp = start.addingTimeInterval(time)
            let fix = CLLocation(coordinate: Geo.move(origin, bearing: 0, meters: meters),
                                 altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                                 course: 0, speed: speed, timestamp: stamp)
            sample.accept(fix, since: start, now: stamp.addingTimeInterval(age))
        }
        feed(-1, 10, 5)
        feed(1, 10, 5, age: 8)
        precondition(sample.timestamp == nil)
        feed(1, 0, -1)
        feed(2, 20.1168, -1)
        precondition(sample.speed == nil && sample.gap == 1)
        precondition(abs(sample.estimate! / 0.44704 - 45) < 0.001)
        feed(2, 20, 1)
        feed(1, 1, 9)
        precondition(sample.speed == nil)
        feed(3, 20.1168, 0)
        precondition(sample.speed == 0 && sample.estimate == 0)
        feed(4, 3000, 5.0)
        precondition(sample.speed == 5.0 && sample.estimate == nil)
        precondition(!sample.fresh(at: start.addingTimeInterval(10)))
        print("PASS unavailable vs zero vs valid iOS speed, 45 mph from positions, old fixes and jumps")
    }
}
