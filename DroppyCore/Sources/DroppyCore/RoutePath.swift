import Foundation

/// A polyline with cumulative distances, so positions can be expressed as
/// "meters along the route" and looked up quickly in either direction.
public struct RoutePath: Sendable {
    public let points: [Coordinate]
    /// `cumulative[i]` is the distance in meters from `points[0]` to `points[i]`.
    public let cumulative: [Double]
    public let bounds: GeoBox?

    public init(points raw: [Coordinate]) {
        var pts: [Coordinate] = []
        pts.reserveCapacity(raw.count)
        for p in raw where p.isValid {
            if let last = pts.last, Geo.distance(last, p) < 0.5 { continue }
            pts.append(p)
        }
        var cum: [Double] = []
        cum.reserveCapacity(pts.count)
        var total = 0.0
        for i in pts.indices {
            if i > 0 { total += Geo.distance(pts[i - 1], pts[i]) }
            cum.append(total)
        }
        points = pts
        cumulative = cum
        bounds = GeoBox(points: pts)
    }

    public var length: Double { cumulative.last ?? 0 }
    public var isEmpty: Bool { points.count < 2 }

    /// Index of the segment (points[i] -> points[i+1]) containing `distance`.
    func segmentIndex(at distance: Double) -> Int {
        guard points.count >= 2 else { return 0 }
        if distance <= 0 { return 0 }
        if distance >= length { return points.count - 2 }
        var lo = 0, hi = cumulative.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if cumulative[mid] <= distance { lo = mid } else { hi = mid }
        }
        return min(lo, points.count - 2)
    }

    public func coordinate(at distance: Double) -> Coordinate {
        guard points.count >= 2 else { return points.first ?? Coordinate(latitude: 0, longitude: 0) }
        let i = segmentIndex(at: distance)
        let segLen = cumulative[i + 1] - cumulative[i]
        let t = segLen > 0 ? min(1, max(0, (distance - cumulative[i]) / segLen)) : 0
        return Geo.interpolate(points[i], points[i + 1], fraction: t)
    }

    /// Direction of travel at `distance`, in degrees.
    public func bearing(at distance: Double) -> Double {
        guard points.count >= 2 else { return 0 }
        let i = segmentIndex(at: distance)
        return Geo.bearing(from: points[i], to: points[i + 1])
    }

    public struct Projection: Sendable, Equatable {
        /// Meters along the route of the closest point.
        public let distanceAlong: Double
        /// Meters between the queried position and the route.
        public let crossTrack: Double
    }

    /// Closest point on the route to `c`. With `window`, only segments overlapping
    /// that range of route distances are searched (fast incremental tracking).
    public func project(_ c: Coordinate, window: ClosedRange<Double>? = nil) -> Projection? {
        guard points.count >= 2 else { return nil }
        let first: Int, last: Int
        if let window {
            first = segmentIndex(at: window.lowerBound)
            last = segmentIndex(at: window.upperBound)
        } else {
            first = 0
            last = points.count - 2
        }
        let proj = LocalProjection(origin: c)
        var best: Projection?
        for i in first...last {
            let a = proj.project(points[i]), b = proj.project(points[i + 1])
            let dx = b.x - a.x, dy = b.y - a.y
            let len2 = dx * dx + dy * dy
            var t = 0.0
            if len2 > 0 { t = max(0, min(1, -(a.x * dx + a.y * dy) / len2)) }
            let px = a.x + t * dx, py = a.y + t * dy
            let dist = (px * px + py * py).squareRoot()
            if best == nil || dist < best!.crossTrack {
                let along = cumulative[i] + t * (cumulative[i + 1] - cumulative[i])
                best = Projection(distanceAlong: along, crossTrack: dist)
            }
        }
        return best
    }

    /// Points along the route every `spacing` meters within [start, end].
    public func samples(from start: Double, to end: Double, spacing: Double) -> [(distance: Double, coordinate: Coordinate)] {
        guard points.count >= 2, spacing > 0 else { return [] }
        let s = max(0, start), e = min(length, end)
        guard e >= s else { return [] }
        var out: [(Double, Coordinate)] = []
        out.reserveCapacity(Int((e - s) / spacing) + 2)
        var d = s
        while d < e {
            out.append((d, coordinate(at: d)))
            d += spacing
        }
        out.append((e, coordinate(at: e)))
        return out
    }

    /// The polyline between two route distances, for drawing.
    public func slice(from start: Double, to end: Double) -> [Coordinate] {
        guard points.count >= 2 else { return points }
        let s = max(0, min(start, end)), e = min(length, max(start, end))
        let i0 = segmentIndex(at: s), i1 = segmentIndex(at: e)
        var out = [coordinate(at: s)]
        if i1 > i0 { out.append(contentsOf: points[(i0 + 1)...i1]) }
        out.append(coordinate(at: e))
        return out
    }

    /// Drops points closer than `spacing` meters to the previously kept point.
    /// Used to store trip breadcrumbs compactly.
    public static func thinned(_ points: [Coordinate], spacing: Double) -> [Coordinate] {
        guard var last = points.first else { return [] }
        var out = [last]
        for p in points.dropFirst() where Geo.distance(last, p) >= spacing {
            out.append(p)
            last = p
        }
        if let tail = points.last, tail != out.last { out.append(tail) }
        return out
    }
}
