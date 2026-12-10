import CoreLocation
import Foundation

/// Small geography helpers (distances, bearings, moving a point).
enum Geo {
    static let earthRadius = 6_371_000.0

    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let dLat = (b.latitude - a.latitude) * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let lat1 = a.latitude * .pi / 180
        let lat2 = b.latitude * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadius * atan2(sqrt(h), sqrt(1 - h))
    }

    /// Compass bearing in degrees (0 = north, 90 = east).
    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let p1 = a.latitude * .pi / 180
        let p2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(p2)
        let x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dLon)
        let deg = atan2(y, x) * 180 / .pi
        return (deg + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Moves a point `meters` in direction `bearing`. Accurate enough for short steps.
    static func move(_ p: CLLocationCoordinate2D, bearing: Double, meters: Double) -> CLLocationCoordinate2D {
        let b = bearing * .pi / 180
        let dLat = meters * cos(b) / earthRadius
        let dLon = meters * sin(b) / (earthRadius * cos(p.latitude * .pi / 180))
        return CLLocationCoordinate2D(latitude: p.latitude + dLat * 180 / .pi,
                                      longitude: p.longitude + dLon * 180 / .pi)
    }

    /// Angle between two bearings, 0...180.
    static func turnAngle(_ inBearing: Double, _ outBearing: Double) -> Double {
        var t = abs(outBearing - inBearing).truncatingRemainder(dividingBy: 360)
        if t > 180 { t = 360 - t }
        return t
    }

    /// Parses "40.758, -73.985" style text.
    static func parseLatLng(_ text: String) -> CLLocationCoordinate2D? {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == " " }).filter { !$0.isEmpty }
        guard parts.count == 2,
              let lat = Double(parts[0]), let lon = Double(parts[1]),
              (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    static func formatDuration(seconds: Double) -> String {
        let mins = Int((seconds / 60).rounded())
        return mins < 60 ? "\(mins) min" : "\(mins / 60) h \(mins % 60) min"
    }
}
