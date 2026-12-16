import CoreLocation
import Foundation

/// Driving routes with the posted speed limit of every road along the way.
///
/// Uses the free Valhalla service run by FOSSGIS (valhalla1.openstreetmap.de), which reads
/// OpenStreetMap data. Step 1 asks for a car route. Step 2 sends that route back to
/// "trace_attributes", which lists each road on it with its speed limit. Where OpenStreetMap
/// has no posted limit for a road, Valhalla's usual speed for that road is used instead.
enum SpeedLimits {
    private static let base = URL(string: "https://valhalla1.openstreetmap.de")!

    static func route(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) async throws -> RouteFinder.Result {
        // 1. The car route.
        let routeReq: [String: Any] = [
            "locations": [["lat": a.latitude, "lon": a.longitude], ["lat": b.latitude, "lon": b.longitude]],
            "costing": "auto",
            "units": "kilometers",
        ]
        let routeJSON = try await post("route", routeReq)
        guard let trip = routeJSON["trip"] as? [String: Any],
              let leg = (trip["legs"] as? [[String: Any]])?.first,
              let routeShape = leg["shape"] as? String, !routeShape.isEmpty else {
            throw failure("No driving route found")
        }
        let summary = leg["summary"] as? [String: Any]
        let distance = ((summary?["length"] as? NSNumber)?.doubleValue ?? 0) * 1000
        let time = (summary?["time"] as? NSNumber)?.doubleValue ?? 0

        // 2. The speed limit of each road on it.
        let traceReq: [String: Any] = [
            "encoded_polyline": routeShape,
            "costing": "auto",
            "shape_match": "edge_walk",
            "units": "kilometers",
            "filters": [
                "attributes": ["edge.speed_limit", "edge.speed", "edge.begin_shape_index",
                               "edge.end_shape_index", "shape"],
                "action": "include",
            ],
        ]
        if let trace = try? await post("trace_attributes", traceReq),
           let r = fromTrace(trace, distance: distance, time: time) {
            return r
        }
        // Fallback: the route alone, each turn-to-turn stretch at Valhalla's average speed.
        return fromManeuvers(shape: routeShape, leg: leg, distance: distance, time: time)
    }

    private static func fromTrace(_ json: [String: Any], distance: Double, time: Double) -> RouteFinder.Result? {
        guard let shape = json["shape"] as? String else { return nil }
        let points = decodePolyline6(shape)
        guard points.count >= 2, let edges = json["edges"] as? [[String: Any]] else { return nil }
        let segs = points.count - 1
        var speeds = [Double?](repeating: nil, count: segs)
        var posted = [Bool](repeating: false, count: segs)
        for e in edges {
            guard let begin = (e["begin_shape_index"] as? NSNumber)?.intValue,
                  let end = (e["end_shape_index"] as? NSNumber)?.intValue,
                  begin >= 0, end > begin else { continue }
            let limit = (e["speed_limit"] as? NSNumber)?.doubleValue ?? 0 // 0 or missing = no posted limit
            let typical = (e["speed"] as? NSNumber)?.doubleValue ?? 0
            let isPosted = (5...200).contains(limit)
            let kph: Double
            if isPosted { kph = limit } else if (5...200).contains(typical) { kph = typical } else { continue }
            for s in begin..<min(end, segs) {
                speeds[s] = kph / 3.6
                posted[s] = isPosted
            }
        }
        guard speeds.contains(where: { $0 != nil }) else { return nil }
        return RouteFinder.Result(points: points, distance: distance, expectedTime: time,
                                  speeds: fillGaps(speeds), posted: posted)
    }

    private static func fromManeuvers(shape: String, leg: [String: Any], distance: Double, time: Double) -> RouteFinder.Result {
        let points = decodePolyline6(shape)
        let segs = max(points.count - 1, 0)
        var speeds = [Double?](repeating: nil, count: segs)
        for m in (leg["maneuvers"] as? [[String: Any]]) ?? [] {
            guard let begin = (m["begin_shape_index"] as? NSNumber)?.intValue,
                  let end = (m["end_shape_index"] as? NSNumber)?.intValue,
                  let t = (m["time"] as? NSNumber)?.doubleValue,
                  let km = (m["length"] as? NSNumber)?.doubleValue,
                  begin >= 0, end > begin, t > 0, km > 0 else { continue }
            for s in begin..<min(end, segs) { speeds[s] = km * 1000 / t }
        }
        let has = speeds.contains(where: { $0 != nil })
        return RouteFinder.Result(points: points, distance: distance, expectedTime: time,
                                  speeds: has ? fillGaps(speeds) : nil, posted: nil)
    }

    /// Pieces with no speed take the speed of the nearest piece before them (or after).
    private static func fillGaps(_ input: [Double?]) -> [Double] {
        var out = input
        var last: Double?
        for i in out.indices { if out[i] == nil { out[i] = last } else { last = out[i] } }
        var next: Double?
        for i in out.indices.reversed() { if out[i] == nil { out[i] = next } else { next = out[i] } }
        return out.map { $0 ?? TravelMode.drive.speed }
    }

    private static func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("LocaShift-iOS", forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw failure("Route service error")
        }
        return json
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "LocaShift", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// Decodes a Google-style encoded polyline with 6 decimal places (Valhalla's format).
    static func decodePolyline6(_ encoded: String) -> [CLLocationCoordinate2D] {
        let bytes = Array(encoded.utf8)
        var out: [CLLocationCoordinate2D] = []
        var index = 0
        var lat = 0
        var lon = 0
        func next() -> Int? {
            var result = 0
            var shift = 0
            while index < bytes.count {
                let b = Int(bytes[index]) - 63
                index += 1
                result |= (b & 0x1f) << shift
                shift += 5
                if b < 0x20 { return (result & 1) != 0 ? ~(result >> 1) : (result >> 1) }
            }
            return nil
        }
        while index < bytes.count {
            guard let dLat = next(), let dLon = next() else { break }
            lat += dLat
            lon += dLon
            out.append(CLLocationCoordinate2D(latitude: Double(lat) / 1e6, longitude: Double(lon) / 1e6))
        }
        return out
    }
}
