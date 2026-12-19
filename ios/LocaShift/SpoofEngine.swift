import CoreLocation
import Foundation
import Combine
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

    var presets: [Int] {
        switch self {
        case .walk: return [2, 3, 5]
        case .bike: return [8, 12, 18]
        case .drive: return [25, 45, 65]
        }
    }

    var maximumMPH: Int {
        switch self {
        case .walk: return 8
        case .bike: return 30
        case .drive: return 80
        }
    }

    var transport: MKDirectionsTransportType {
        self == .drive ? .automobile : .walking
    }
}

/// Holds the fake position, moves it over time, and sends one position at a time to the iPhone.
@MainActor
final class SpoofEngine: ObservableObject {
    enum Mode { case off, hold, travel, joystick }

    @Published private(set) var mode: Mode = .off
    @Published private(set) var position: CLLocationCoordinate2D?
    @Published private(set) var currentSpeed: Double = 0
    /// Speed limit (m/s) of the road the fake drive is on, or nil when not following limits.
    @Published private(set) var currentLimit: Double?
    /// True when `currentLimit` is a posted limit, false when it's the road's typical speed.
    @Published private(set) var currentLimitPosted = false
    @Published private(set) var remainingRoute: [CLLocationCoordinate2D] = []
    @Published private(set) var lastError: String?
    @Published private(set) var connected = false
    @Published private(set) var checking = false
    @Published private(set) var stopping = false
    @Published private(set) var clearPending = false
    @Published private(set) var detail = "Ready to test."
    @Published private(set) var verifiedPort: UInt16?
    var busy: Bool { checking || stopping }
    var canConfigure: Bool { !isActive && !busy && !clearPending }
    @Published var travelMode: TravelMode = .walk {
        didSet {
            guard oldValue != travelMode else { return }
            manualMPH = nil
            currentLimit = nil
            currentSpeed = 0
        }
    }
    @Published private(set) var manualMPH: Int?
    @Published private(set) var paused = false
    private var previousTargets: [TravelMode: Int] = [:]
    var selectedMPH: Int { previousTargets[travelMode] ?? travelMode.presets[1] }
    var manualMPS: Double? { manualMPH.map { Double($0) * 0.44704 } }

    func selectSpeed(_ mph: Int?) {
        if let mph {
            let value = min(max(mph, 1), travelMode.maximumMPH)
            previousTargets[travelMode] = value
            manualMPH = value
            currentLimit = nil
        } else if manualMPH != nil {
            manualMPH = nil
            // Discard a high manual target when re-entering the automatic ramp.
            currentSpeed = 0
            speedFactor = 1
        }
    }

    func togglePause() {
        guard mode == .travel else { return }
        paused.toggle()
        currentSpeed = 0
        updateTimer()
        if paused { push() }
    }

    @Published var realistic = true

    var isActive: Bool { mode != .off }

    private var route: [CLLocationCoordinate2D] = []
    private var nextIdx = 0
    private var routeAverageSpeed: Double?
    private var routeSpeeds: [Double]?
    private var routePosted: [Bool]?
    private var joyBearing = 0.0
    private var joyMagnitude = 0.0
    private var speedFactor = 1.0
    private var bearing = 0.0
    private var timer: Timer?
    private var playback = PlaybackClock()
    private(set) var delivery = DeliveryWindow()
    @Published var smoothMovement = true {
        didSet {
            guard smoothMovement != oldValue else { return }
            delivery = DeliveryWindow()
            updateTimer()
        }
    }
    private var interval: TimeInterval {
        let moving = !paused && (mode == .travel || mode == .joystick)
        return moving && smoothMovement ? PlaybackClock.smoothInterval : PlaybackClock.standardInterval
    }
    private var operation: LinkRequest?
    private var expiry: Task<Void, Never>?
    private let device = DeviceLink.shared
    private let keepAlive = KeepAlive()

    // MARK: - Commands

    func teleport(to c: CLLocationCoordinate2D) {
        guard !stopping, !clearPending else { return }
        if !isActive { lastError = nil }
        paused = false
        position = c
        currentLimit = nil
        route = []
        remainingRoute = []
        currentSpeed = 0
        mode = .hold
        startIfNeeded()
        push()
    }

    /// Follows `points` (e.g. an Apple Maps route). Starts from the current fake position.
    func travel(along points: [CLLocationCoordinate2D], averageSpeed: Double?,
                speeds: [Double]? = nil, posted: [Bool]? = nil) {
        guard isActive, !points.isEmpty, position != nil else { return }
        paused = false
        route = points
        nextIdx = 0
        routeAverageSpeed = averageSpeed
        routeSpeeds = (speeds?.count == points.count - 1) ? speeds : nil
        routePosted = posted
        currentLimit = nil
        mode = .travel
        updateRemaining()
        startIfNeeded()
    }

    func setJoystick(bearing b: Double, magnitude m: Double) {
        guard isActive, !paused, position != nil else { return }
        let before = mode
        if m < 0.1 {
            joyMagnitude = 0
            if mode == .joystick { mode = .hold; currentSpeed = 0 }
        } else {
            joyBearing = b
            joyMagnitude = min(m, 1)
            currentLimit = nil
            mode = .joystick
            route = []
            remainingRoute = []
        }
        if before != mode { updateTimer() }
    }

    /// Cancel queued work before clearing so an earlier attempt cannot resume the route.
    func stop() {
        guard !stopping else { return }
        expiry?.cancel()
        operation?.cancel()
        operation = nil
        checking = false
        stopping = true
        timer?.invalidate()
        timer = nil
        delivery = DeliveryWindow()
        paused = false
        mode = .off
        route = []
        remainingRoute = []
        currentSpeed = 0
        currentLimit = nil
        connected = false
        verifiedPort = nil
        lastError = nil
        detail = "Restoring real GPS…"
        device.queue.async { [device] in
            let result = Result { try device.clear() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.keepAlive.stop()
                self.stopping = false
                switch result {
                case .success:
                    self.clearPending = false
                    self.detail = "Simulation stopped."
                case .failure(let error):
                    self.clearPending = true
                    self.lastError = "Couldn’t confirm STOP. " + error.localizedDescription
                    self.detail = self.lastError ?? ""
                }
            }
        }
    }

    /// Startup and Setup share the same serial connection. Neither sends a location.
    func onForeground() {
        guard PairingStore.exists, !busy, !clearPending else { return }
        if isActive {
            if lastError != nil { repair() }
        } else if verifiedPort == nil && LinkSettings.load().deviceIP == LinkSettings.defaultIP {
            checkConnection()
        }
    }

    func checkConnection() {
        guard canConfigure, PairingStore.exists else { return }
        submit(nil)
    }

    func repair() {
        guard !busy else { return }
        if clearPending { stop(); return }
        guard operation == nil else { return }
        LinkSettings.forgetPort()
        lastError = nil
        if isActive { push() } else { checkConnection() }
    }

    func settingsChanged() {
        guard canConfigure else { return }
        expiry?.cancel()
        lastError = nil
        verifiedPort = nil
        detail = "Ready to test."
        LinkSettings.forgetPort()
        device.queue.async { [device] in device.disconnect() }
    }

    // MARK: - Loop

    private func startIfNeeded() {
        expiry?.cancel()
        keepAlive.start()
        delivery = DeliveryWindow()
        updateTimer()
    }

    private func updateTimer() {
        playback.reset()
        guard isActive else { return }
        if timer?.timeInterval == interval { return }
        timer?.invalidate()
        let clock = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        clock.tolerance = interval * 0.05
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
    }

    private func tick() {
        guard isActive, !stopping, connected, lastError == nil else { return }
        let period = interval
        guard let dt = playback.consume(at: ProcessInfo.processInfo.systemUptime,
                                        ready: operation == nil, interval: period) else { return }
        step(dt)
        if interval != period { updateTimer() }
        push()
    }

    func step(_ dt: Double) {
        guard !paused, dt.isFinite, dt > 0, var p = position else { return }
        speedFactor = realistic ? min(max(speedFactor + Double.random(in: -0.04...0.04) * sqrt(min(dt, 1)), 0.85), 1.15) : 1

        switch mode {
        case .off, .hold:
            currentSpeed = 0

        case .joystick:
            currentSpeed = (manualMPS ?? (travelMode.speed * speedFactor)) * joyMagnitude
            bearing = joyBearing
            p = Geo.move(p, bearing: bearing, meters: currentSpeed * dt)

        case .travel:
            let v: Double
            if let manualMPS {
                v = manualMPS
            } else if followingLimits {
                // Speed up and slow down like a car, never above the limit.
                let target = limitSpeed(from: p) * min(speedFactor, 1)
                let accel = target > currentSpeed ? 2.5 : 4.0 // m/s²
                let change = min(max(target - currentSpeed, -accel * dt), accel * dt)
                v = max(currentSpeed + change, 1)
            } else {
                currentLimit = nil
                v = travelSpeed(from: p) * speedFactor
            }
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
                currentLimit = nil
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

    private var followingLimits: Bool {
        travelMode == .drive && !(routeSpeeds ?? []).isEmpty
    }

    /// The current road's limit, slowing early enough for a lower limit or sharp turn ahead.
    private func limitSpeed(from p: CLLocationCoordinate2D) -> Double {
        guard let speeds = routeSpeeds, !speeds.isEmpty else { return travelMode.speed }
        func limit(_ i: Int) -> Double { min(max(speeds[min(max(i, 0), speeds.count - 1)], 2), 40) }
        let seg = nextIdx - 1
        let here = limit(seg)
        currentLimit = here
        let segIndex = min(max(seg, 0), speeds.count - 1)
        currentLimitPosted = routePosted.map { segIndex < $0.count ? $0[segIndex] : false } ?? false

        // Look ahead up to 250 m and brake in time (about 2.5 m/s²) for anything slower.
        var v = here
        var dist = nextIdx < route.count ? Geo.distance(p, route[nextIdx]) : 0
        var i = nextIdx
        while i < route.count - 1, dist < 250 {
            let upcoming = limit(i)
            v = min(v, (upcoming * upcoming + 2 * 2.5 * dist).squareRoot())
            if i + 2 < route.count {
                let turn = Geo.turnAngle(Geo.bearing(route[i], route[i + 1]), Geo.bearing(route[i + 1], route[i + 2]))
                if turn > 50 {
                    let d = Geo.distance(p, route[i + 1])
                    v = min(v, (25 + 2 * 2.5 * d).squareRoot()) // ~18 km/h through the turn
                }
            }
            dist += Geo.distance(route[i], route[i + 1])
            i += 1
        }
        if v > 4, nextIdx < route.count - 1 {
            let corner = route[nextIdx]
            if Geo.distance(p, corner) < 30 {
                let turn = Geo.turnAngle(Geo.bearing(p, corner), Geo.bearing(corner, route[nextIdx + 1]))
                if turn > 50 { v = min(v, 5) }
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

    private func push() {
        guard isActive, var c = position, operation == nil, !stopping, lastError == nil else { return }
        if mode == .hold && realistic && !paused && manualMPH == nil {
            let wobble = 0.6
            c = Geo.move(c, bearing: Double.random(in: 0..<360), meters: abs(Double.random(in: -1...1)) * wobble)
        }
        submit(c)
    }

    private func submit(_ target: CLLocationCoordinate2D?) {
        guard operation == nil else { return }
        expiry?.cancel()
        let token = LinkRequest()
        operation = token
        lastError = nil
        if !connected {
            checking = true
            verifiedPort = nil
            detail = "Checking connection…"
        }
        let settings = LinkSettings.load()
        device.queue.async { [device, weak self] in
            let result = Result {
                try device.perform(target: target, settings: settings, request: token) { message in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.operation === token else { return }
                        self.connected = false
                        self.verifiedPort = nil
                        self.checking = true
                        self.detail = message
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.operation === token else { return }
                self.operation = nil
                self.checking = false
                switch result {
                case .success(let port):
                    let first = !self.connected
                    self.connected = target != nil
                    if target != nil { self.delivery.record() }
                    if first {
                        self.playback.reset()
                        self.verifiedPort = port
                        self.detail = target == nil ? "Connection verified on port \(port). No location sent." : "Sending updates on port \(port)."
                    }
                    if target == nil {
                        // A command may have arrived during startup. Send the current pin once.
                        if self.isActive { self.push() } else { self.expireIdleConnection() }
                    }
                case .failure(let error):
                    self.connected = false
                    self.verifiedPort = nil
                    self.lastError = error.localizedDescription
                    self.detail = error.localizedDescription
                    self.currentSpeed = 0
                }
            }
        }
    }

    private func expireIdleConnection() {
        expiry = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 45_000_000_000) } catch { return }
            guard let self, !Task.isCancelled, self.canConfigure else { return }
            self.verifiedPort = nil
            self.detail = "Last test passed. The next command will reconnect."
            self.device.queue.async { [device = self.device] in device.disconnect() }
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
