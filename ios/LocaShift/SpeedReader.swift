import Foundation
import Combine
import CoreLocation

/// Observes the feed available to this app only while the speed panel is visible.
/// No file, analytics event or network request is produced.
final class SpeedReader: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var sample = SpeedSample()
    @Published private(set) var problem: String?
    @Published private(set) var listening = false
    private let manager = CLLocationManager()
    private var started = Date.distantFuture

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
    }

    func start() {
        guard !listening else { return }
        problem = nil
        listening = true
        started = Date()
        sample = SpeedSample()
        configure()
    }

    private func configure() {
        guard listening else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            problem = nil
            manager.startUpdatingLocation()
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        default:
            manager.stopUpdatingLocation()
            sample = SpeedSample()
            problem = "Allow location access in Settings to read iPhone speed."
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        configure()
    }

    func stop() {
        listening = false
        manager.stopUpdatingLocation()
        started = .distantFuture
        sample = SpeedSample()
        problem = nil
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard listening else { return }
        let now = Date()
        var next = sample
        for fix in locations { next.accept(fix, since: started, now: now) }
        if next.timestamp != sample.timestamp {
            problem = nil
            sample = next
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard listening else { return }
        problem = (error as? CLError)?.code == .denied
            ? "Location access is off." : "Waiting for a location update…"
    }
}
