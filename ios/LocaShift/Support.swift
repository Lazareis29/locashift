import CoreLocation
import Foundation
import MapKit
import SwiftUI

// MARK: - Routes (Apple Maps directions, free on iPhone)

enum RouteFinder {
    struct Result {
        let points: [CLLocationCoordinate2D]
        let distance: Double      // meters
        let expectedTime: Double  // seconds
        /// Speed (m/s) for each piece between two points: the road's speed limit when known.
        var speeds: [Double]? = nil
        /// For each piece: true when its speed is a posted speed limit.
        var posted: [Bool]? = nil
        var averageSpeed: Double? { expectedTime > 0 ? distance / expectedTime : nil }
    }

    /// Drive routes come with each road's speed limit (OpenStreetMap, via Valhalla);
    /// if that service can't be reached, Apple Maps directions are used.
    static func route(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D,
                      mode: TravelMode) async throws -> Result {
        if mode == .drive, let r = try? await SpeedLimits.route(from: a, to: b), r.points.count >= 2 {
            return r
        }
        return try await appleRoute(from: a, to: b, mode: mode)
    }

    static func appleRoute(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D,
                           mode: TravelMode) async throws -> Result {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: a))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: b))
        request.transportType = mode.transport
        let response = try await MKDirections(request: request).calculate()
        guard let r = response.routes.first else {
            throw NSError(domain: "LocaShift", code: 1, userInfo: [NSLocalizedDescriptionKey: "No route found"])
        }
        let poly = r.polyline
        var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: poly.pointCount)
        poly.getCoordinates(&coords, range: NSRange(location: 0, length: poly.pointCount))
        return Result(points: coords, distance: r.distance, expectedTime: r.expectedTravelTime)
    }
}

// MARK: - Saved spots

struct Place: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var lat: Double
    var lon: Double
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

@MainActor
final class PlacesStore: ObservableObject {
    @Published private(set) var places: [Place] = []
    private let key = "savedPlaces"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let list = try? JSONDecoder().decode([Place].self, from: data) {
            places = list
        }
    }

    func add(_ p: Place) { places.append(p); save() }
    func remove(at offsets: IndexSet) { places.remove(atOffsets: offsets); save() }

    private func save() {
        if let data = try? JSONEncoder().encode(places) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// MARK: - Joystick

/// Round on-screen joystick. Reports a compass bearing (0 = up/north) and strength 0...1.
struct JoystickView: View {
    var onMove: (Double, Double) -> Void
    @State private var knob: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let baseR = size / 2
            let knobR = baseR * 0.4
            let maxR = baseR - knobR
            ZStack {
                Circle().fill(.black.opacity(0.35))
                Circle().stroke(.white.opacity(0.8), lineWidth: 2)
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: knobR * 2, height: knobR * 2)
                    .offset(knob)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        var dx = g.location.x - baseR
                        var dy = g.location.y - baseR
                        let dist = sqrt(dx * dx + dy * dy)
                        if dist > maxR, dist > 0 {
                            dx *= maxR / dist
                            dy *= maxR / dist
                        }
                        knob = CGSize(width: dx, height: dy)
                        let mag = maxR > 0 ? min(dist / maxR, 1) : 0
                        var b = atan2(Double(dx), Double(-dy)) * 180 / .pi
                        if b < 0 { b += 360 }
                        onMove(b, mag)
                    }
                    .onEnded { _ in
                        knob = .zero
                        onMove(0, 0)
                    }
            )
        }
    }
}
