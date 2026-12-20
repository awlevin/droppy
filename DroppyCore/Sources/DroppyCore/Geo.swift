import Foundation

/// A WGS84 latitude/longitude pair in degrees. DroppyCore has no CoreLocation
/// dependency so it can run (and be tested) anywhere.
public struct Coordinate: Hashable, Codable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isValid: Bool {
        latitude.isFinite && longitude.isFinite
            && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }
}

public enum Geo {
    /// Mean Earth radius in meters (IUGG).
    public static let earthRadius = 6_371_008.8

    @inline(__always) static func rad(_ deg: Double) -> Double { deg * .pi / 180 }
    @inline(__always) static func deg(_ rad: Double) -> Double { rad * 180 / .pi }

    /// Great-circle distance in meters (haversine).
    public static func distance(_ a: Coordinate, _ b: Coordinate) -> Double {
        let dLat = rad(b.latitude - a.latitude)
        let dLon = rad(b.longitude - a.longitude)
        let s = sin(dLat / 2) * sin(dLat / 2)
            + cos(rad(a.latitude)) * cos(rad(b.latitude)) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadius * atan2(sqrt(s), sqrt(max(0, 1 - s)))
    }

    /// Initial bearing from `a` to `b`, in degrees within 0..<360.
    public static func bearing(from a: Coordinate, to b: Coordinate) -> Double {
        let lat1 = rad(a.latitude), lat2 = rad(b.latitude)
        let dLon = rad(b.longitude - a.longitude)
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return normalizeDegrees(deg(atan2(y, x)))
    }

    /// The point `distance` meters from `origin` along the initial `bearing`.
    public static func destination(from origin: Coordinate, bearing: Double, distance: Double) -> Coordinate {
        let delta = distance / earthRadius
        let theta = rad(bearing)
        let lat1 = rad(origin.latitude), lon1 = rad(origin.longitude)
        let lat2 = asin(sin(lat1) * cos(delta) + cos(lat1) * sin(delta) * cos(theta))
        let lon2 = lon1 + atan2(sin(theta) * sin(delta) * cos(lat1), cos(delta) - sin(lat1) * sin(lat2))
        var lon = deg(lon2)
        if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }
        return Coordinate(latitude: deg(lat2), longitude: lon)
    }

    /// Linear interpolation in degrees. Accurate enough for route segments, which
    /// are short (well under a few km) and never cross the antimeridian in practice.
    public static func interpolate(_ a: Coordinate, _ b: Coordinate, fraction t: Double) -> Coordinate {
        Coordinate(
            latitude: a.latitude + (b.latitude - a.latitude) * t,
            longitude: a.longitude + (b.longitude - a.longitude) * t
        )
    }

    /// Smallest absolute difference between two headings, in 0...180 degrees.
    public static func angleDifference(_ a: Double, _ b: Double) -> Double {
        let d = abs(normalizeDegrees(a) - normalizeDegrees(b))
        return d > 180 ? 360 - d : d
    }

    public static func normalizeDegrees(_ value: Double) -> Double {
        let r = value.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }
}

/// A local flat-earth projection centered on a reference point, in meters.
/// Good to well under 0.1% error within a few km of the reference, which is all
/// we use it for (projecting a position onto nearby route segments).
struct LocalProjection {
    let origin: Coordinate
    let metersPerDegLat: Double
    let metersPerDegLon: Double

    init(origin: Coordinate) {
        self.origin = origin
        metersPerDegLat = Geo.earthRadius * .pi / 180
        metersPerDegLon = metersPerDegLat * cos(Geo.rad(origin.latitude))
    }

    func project(_ c: Coordinate) -> (x: Double, y: Double) {
        ((c.longitude - origin.longitude) * metersPerDegLon, (c.latitude - origin.latitude) * metersPerDegLat)
    }
}

/// Axis-aligned lat/lon box.
public struct GeoBox: Sendable, Equatable {
    public var minLatitude: Double
    public var maxLatitude: Double
    public var minLongitude: Double
    public var maxLongitude: Double

    public init(minLatitude: Double, maxLatitude: Double, minLongitude: Double, maxLongitude: Double) {
        self.minLatitude = minLatitude
        self.maxLatitude = maxLatitude
        self.minLongitude = minLongitude
        self.maxLongitude = maxLongitude
    }

    public init?(points: [Coordinate]) {
        guard let first = points.first else { return nil }
        var box = GeoBox(minLatitude: first.latitude, maxLatitude: first.latitude,
                         minLongitude: first.longitude, maxLongitude: first.longitude)
        for p in points.dropFirst() {
            box.minLatitude = min(box.minLatitude, p.latitude)
            box.maxLatitude = max(box.maxLatitude, p.latitude)
            box.minLongitude = min(box.minLongitude, p.longitude)
            box.maxLongitude = max(box.maxLongitude, p.longitude)
        }
        self = box
    }

    public var center: Coordinate {
        Coordinate(latitude: (minLatitude + maxLatitude) / 2, longitude: (minLongitude + maxLongitude) / 2)
    }

    /// Grows the box by roughly `meters` on every side.
    public func expanded(by meters: Double) -> GeoBox {
        let dLat = meters / (Geo.earthRadius * .pi / 180)
        let cosLat = max(0.01, cos(Geo.rad(center.latitude)))
        let dLon = dLat / cosLat
        return GeoBox(minLatitude: minLatitude - dLat, maxLatitude: maxLatitude + dLat,
                      minLongitude: minLongitude - dLon, maxLongitude: maxLongitude + dLon)
    }

    public func contains(_ c: Coordinate) -> Bool {
        (minLatitude...maxLatitude).contains(c.latitude) && (minLongitude...maxLongitude).contains(c.longitude)
    }
}
