import CoreLocation
import Foundation
import MapKit

enum TravelMode: String, CaseIterable, Identifiable {
    case walk = "Walk", bike = "Bike", drive = "Drive"
    var id: String { rawValue }

    /// Fixed speed in m/s (Drive uses the route's own average speed when it has one).
    var speed: Double {
        switch self {
        case .walk: return 1.4   // ~5 km/h
        case .bike: return 4.5   // ~16 km/h
        case .drive: return 13.9 // ~50 km/h
        }
    }

    var transport: MKDirectionsTransportType {
        self == .drive ? .automobile : .walking
    }
}

/// Holds the fake position, moves it over time, and pushes it to the iPhone once per second.
@MainActor
final class SpoofEngine: ObservableObject {
    enum Mode { case off, hold, travel, joystick }

    @Published private(set) var mode: Mode = .off
    @Published private(set) var position: CLLocationCoordinate2D?
    @Published private(set) var currentSpeed: Double = 0
    @Published private(set) var remainingRoute: [CLLocationCoordinate2D] = []
    @Published private(set) var lastError: String?
    @Published private(set) var connected = false
    @Published private(set) var connecting = false
    @Published var travelMode: TravelMode = .walk
    @Published var realistic = true

    var isActive: Bool { mode != .off }

    private var route: [CLLocationCoordinate2D] = []
    private var nextIdx = 0
    private var routeAverageSpeed: Double?
    private var joyBearing = 0.0
    private var joyMagnitude = 0.0
    private var speedFactor = 1.0
    private var bearing = 0.0
    private var timer: Timer?
    private var lastTick = Date()
    private var pushInFlight = false
    private let keepAlive = KeepAlive()

    // MARK: - Commands

    func teleport(to c: CLLocationCoordinate2D) {
        position = c
        route = []
        remainingRoute = []
        currentSpeed = 0
        mode = .hold
        startIfNeeded()
        push()
    }

    /// Follows `points` (e.g. an Apple Maps route). Starts from the current fake position.
    func travel(along points: [CLLocationCoordinate2D], averageSpeed: Double?) {
        guard !points.isEmpty, position != nil else { return }
        route = points
        nextIdx = 0
        routeAverageSpeed = averageSpeed
        mode = .travel
        updateRemaining()
        startIfNeeded()
    }

    func setJoystick(bearing b: Double, magnitude m: Double) {
        guard position != nil else { return }
        if m < 0.1 {
            joyMagnitude = 0
            if mode == .joystick { mode = .hold; currentSpeed = 0 }
        } else {
            joyBearing = b
            joyMagnitude = min(m, 1)
            mode = .joystick
            route = []
            remainingRoute = []
        }
    }

    /// Back to the real GPS.
    func stop() {
        timer?.invalidate()
        timer = nil
        mode = .off
        route = []
        remainingRoute = []
        currentSpeed = 0
        connected = false
        keepAlive.stop()
        DeviceLink.shared.queue.async { DeviceLink.shared.clear() }
    }

    // MARK: - Loop

    private func startIfNeeded() {
        keepAlive.start()
        guard timer == nil else { return }
        lastTick = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        let now = Date()
        let dt = min(now.timeIntervalSince(lastTick), 5)
        lastTick = now
        step(dt)
        push()
    }

    private func step(_ dt: Double) {
        guard var p = position else { return }
        speedFactor = realistic ? min(max(speedFactor + Double.random(in: -0.04...0.04), 0.85), 1.15) : 1

        switch mode {
        case .off, .hold:
            currentSpeed = 0

        case .joystick:
            currentSpeed = travelMode.speed * joyMagnitude * speedFactor
            bearing = joyBearing
            p = Geo.move(p, bearing: bearing, meters: currentSpeed * dt)

        case .travel:
            let v = travelSpeed(from: p) * speedFactor
            var budget = v * dt
            while budget > 0, nextIdx < route.count {
                let target = route[nextIdx]
                let d = Geo.distance(p, target)
                if d > 0.01 { bearing = Geo.bearing(p, target) }
                if d <= budget {
                    p = target
                    budget -= d
                    nextIdx += 1
                } else {
                    p = Geo.move(p, bearing: bearing, meters: budget)
                    budget = 0
                }
            }
            if nextIdx >= route.count {
                mode = .hold
                currentSpeed = 0
                route = []
            } else {
                currentSpeed = v
            }
        }
        position = p
        updateRemaining()
    }

    /// Speed for this stretch, slowing down before sharp corners at bike/drive speeds.
    private func travelSpeed(from p: CLLocationCoordinate2D) -> Double {
        var v = travelMode.speed
        if travelMode == .drive, let avg = routeAverageSpeed, avg > 2 {
            v = min(max(avg, 4), 36)
        }
        if v > 4, nextIdx < route.count - 1 {
            let corner = route[nextIdx]
            if Geo.distance(p, corner) < 30 {
                let turn = Geo.turnAngle(Geo.bearing(p, corner), Geo.bearing(corner, route[nextIdx + 1]))
                if turn > 50 { v = min(v, 5) } // ~18 km/h through the turn
            }
        }
        return v
    }

    private func updateRemaining() {
        guard mode == .travel, let p = position, nextIdx < route.count else {
            if !remainingRoute.isEmpty { remainingRoute = [] }
            return
        }
        remainingRoute = [p] + route[nextIdx...]
    }

    /// Sends the position to the iPhone. Skips a beat if the previous send is still running.
    private func push() {
        guard mode != .off, var c = position, !pushInFlight else { return }
        if realistic {
            // Real GPS wobbles a little, even standing still.
            let wobble = currentSpeed > 0.3 ? 1.5 : 0.6
            c = Geo.move(c, bearing: Double.random(in: 0..<360), meters: abs(Double.random(in: -1...1)) * wobble)
        }
        pushInFlight = true
        if !connected { connecting = true }
        let settings = LinkSettings.load()
        let target = c
        DeviceLink.shared.queue.async { [weak self] in
            let errorText: String?
            do {
                try DeviceLink.shared.set(target, settings: settings)
                errorText = nil
            } catch {
                errorText = error.localizedDescription
            }
            Task { @MainActor in
                guard let self else { return }
                self.pushInFlight = false
                self.connecting = false
                guard self.mode != .off else { return } // stopped meanwhile
                self.lastError = errorText
                self.connected = errorText == nil
            }
        }
    }
}

/// Keeps the app running in the background while a fake location is active.
/// Without this, iOS suspends the app, the connection drops and the iPhone goes back to its real GPS.
final class KeepAlive: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var session: AnyObject?
    private var running = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
    }

    func start() {
        guard !running else { return }
        running = true
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        if #available(iOS 17.0, *) {
            session = CLBackgroundActivitySession()
        }
    }

    func stop() {
        guard running else { return }
        running = false
        manager.stopUpdatingLocation()
        if #available(iOS 17.0, *) {
            (session as? CLBackgroundActivitySession)?.invalidate()
        }
        session = nil
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
