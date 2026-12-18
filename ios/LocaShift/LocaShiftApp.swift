import CoreLocation
import SwiftUI

@main
struct LocaShiftApp: App {
    @StateObject private var engine = SpoofEngine()
    @StateObject private var places = PlacesStore()
    @StateObject private var real = RealLocation()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        _ = try? Loopback.writeConfigFile()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(engine)
                .environmentObject(places)
                .environmentObject(real)
                .onAppear { engine.onForeground() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { engine.onForeground() }
                }
        }
    }
}

/// The phone's real position, used as a starting point before faking begins.
final class RealLocation: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    @Published private(set) var coordinate: CLLocationCoordinate2D?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        manager.startUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let last = locations.last {
            DispatchQueue.main.async { self.coordinate = last.coordinate }
        }
        manager.stopUpdatingLocation() // one fix is enough
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        manager.startUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
