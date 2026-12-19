import CoreLocation
import Foundation

/// The wall clock can change. Consume monotonic time only when the link is free.
/// Short delays count toward distance. Never replay a long suspension as a jump.
struct PlaybackClock {
    private var previous: TimeInterval?
    static let smoothInterval = 0.25
    static let standardInterval = 1.0

    mutating func reset(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        previous = time
    }

    mutating func consume(at time: TimeInterval, ready: Bool, interval: TimeInterval) -> Double? {
        guard ready, time.isFinite else { return nil }
        defer { previous = time }
        guard let previous, time > previous else { return nil }
        let elapsed = time - previous
        return elapsed > max(1.5, 2.5 * interval) ? interval : elapsed
    }
}

/// Rolling frequency of successful native sends. No coordinates or identifiers.
struct DeliveryWindow {
    private var times: [TimeInterval] = []

    mutating func record(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        times.removeAll { now - $0 > 5 }
        times.append(now)
    }

    func rate(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double? {
        let recent = times.filter { now - $0 <= 5 }
        guard let first = recent.first, let last = recent.last, last > first else { return nil }
        return Double(recent.count - 1) / (last - first)
    }
}

/// Read-only Core Location measurements. Keep just the previous fix in memory.
/// A distance estimate must never be substituted for an absent iOS speed.
struct SpeedSample {
    private var previous: CLLocation?
    private(set) var speed: Double?
    private(set) var estimate: Double?
    private(set) var gap: TimeInterval?
    private(set) var simulated: Bool?
    var timestamp: Date? { previous?.timestamp }

    mutating func accept(_ fix: CLLocation, since start: Date, now: Date) {
        let age = now.timeIntervalSince(fix.timestamp)
        guard fix.timestamp >= start, age >= -0.5, age <= 5,
              fix.horizontalAccuracy >= 0, CLLocationCoordinate2DIsValid(fix.coordinate) else { return }
        if let previous {
            let elapsed = fix.timestamp.timeIntervalSince(previous.timestamp)
            guard elapsed > 0 else { return }
            gap = elapsed
            estimate = nil
            if elapsed >= 0.1, elapsed <= 5,
               previous.sourceInformation?.isSimulatedBySoftware == fix.sourceInformation?.isSimulatedBySoftware {
                let value = Geo.distance(fix.coordinate, previous.coordinate) / elapsed
                // Ignore discontinuities such as teleporting or restoring GPS.
                if value.isFinite && value <= 100 { estimate = value }
            }
        }
        speed = fix.speed.isFinite && fix.speed >= 0 ? fix.speed : nil
        simulated = fix.sourceInformation?.isSimulatedBySoftware
        previous = fix
    }

    func fresh(at now: Date) -> Bool {
        guard let timestamp else { return false }
        return (-0.5...5).contains(now.timeIntervalSince(timestamp))
    }
}
