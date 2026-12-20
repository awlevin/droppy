import Foundation

/// A scripted drive used for demos, UI tests and simulator QA: a route, a speed,
/// and the "true" dead stretches where the simulated phone loses service.
public struct SimulatedDrive: Sendable {
    public let route: RoutePath
    public var speed: Double
    /// Route meters where the simulated phone has no service.
    public var deadStretches: [ClosedRange<Double>]
    /// Route meters where the simulation starts.
    public var startDistance: Double

    public init(route: RoutePath, speed: Double, deadStretches: [ClosedRange<Double>], startDistance: Double = 0) {
        self.route = route
        self.speed = speed
        self.deadStretches = deadStretches
        self.startDistance = startDistance
    }

    public struct Fix: Sendable, Equatable {
        public var distance: Double
        public var coordinate: Coordinate
        public var course: Double
        public var speed: Double
        public var isOnline: Bool
        public var finished: Bool
    }

    /// State after `elapsed` seconds of (simulated) driving.
    public func fix(at elapsed: TimeInterval) -> Fix {
        let d = min(route.length, startDistance + max(0, elapsed) * speed)
        return Fix(
            distance: d,
            coordinate: route.coordinate(at: d),
            course: route.bearing(at: d),
            speed: d >= route.length ? 0 : speed,
            isOnline: !deadStretches.contains { $0.contains(d) },
            finished: d >= route.length
        )
    }

    /// Synthetic coverage tiles so the simulated drive has predictions without a
    /// server: cells along the dead stretches read "no FCC coverage", everything
    /// else in the touched tiles reads "LTE in vehicle".
    public func syntheticTiles(carrier: Carrier, now: Date = Date()) -> [CoverageTile] {
        var bitmaps: [String: [UInt8]] = [:]
        let lte = FCCClaim.inVehicleLTE.rawValue
        let fullLTE = UInt8(lte | lte << 2 | lte << 4 | lte << 6)
        func set(_ c: Coordinate, _ claim: FCCClaim) {
            let cell = Geohash.cell(for: c)
            let tile = String(cell.prefix(Geohash.tilePrecision))
            guard let i = Geohash.indexInTile(cell: cell) else { return }
            var bytes = bitmaps[tile] ?? [UInt8](repeating: fullLTE, count: 256)
            let shift = UInt8((i & 3) * 2)
            bytes[i >> 2] = (bytes[i >> 2] & ~(3 << shift)) | (claim.rawValue << shift)
            bitmaps[tile] = bytes
        }
        for (d, c) in route.samples(from: 0, to: route.length, spacing: 40) {
            let dead = deadStretches.contains { $0.contains(d) }
            set(c, dead ? .none : .inVehicleLTE)
            if dead {
                // Widen dead stretches slightly so neighbouring cells agree.
                for bearing in [0.0, 90, 180, 270] {
                    set(Geo.destination(from: c, bearing: bearing, distance: 70), .none)
                }
            }
        }
        return bitmaps.map { CoverageTile(id: $0.key, carrier: carrier, fetchedAt: now, fcc: $0.value, crowd: [:]) }
    }

    /// Denver to Telluride over Kenosha, Monarch and Dallas Divide, coarsely, with
    /// dead stretches roughly where the real ones are. Starts a few minutes short of
    /// the first one so a demo reaches an alert quickly.
    public static func denverToTelluride(speed: Double = 29) -> SimulatedDrive {
        let waypoints: [(Double, Double)] = [
            (39.7392, -104.9903), (39.6403, -105.1880), (39.5219, -105.3047), (39.4053, -105.4740),
            (39.4136, -105.7597), (39.3778, -105.8008), (39.2247, -106.0020), (38.9850, -105.9600),
            (38.8122, -106.1197), (38.5130, -106.0775), (38.4966, -106.3254), (38.4072, -106.4153),
            (38.5458, -106.9253), (38.4670, -107.2900), (38.4430, -107.5550), (38.4783, -107.8762),
            (38.3305, -107.7790), (38.1528, -107.7562), (38.0980, -107.8700), (38.0164, -108.0498),
            (37.9950, -108.0020), (37.9375, -107.8123),
        ]
        let route = RoutePath(points: waypoints.map { Coordinate(latitude: $0.0, longitude: $0.1) })
        // Positions as fractions of the route, so they survive waypoint tweaks.
        let L = route.length
        let dead: [ClosedRange<Double>] = [
            (0.125 * L)...(0.145 * L),  // Bailey to Kenosha Pass
            (0.405 * L)...(0.425 * L),  // Monarch Pass
            (0.55 * L)...(0.585 * L),   // Blue Mesa
            (0.885 * L)...(0.905 * L),  // Dallas Divide
        ]
        return SimulatedDrive(route: route, speed: speed, deadStretches: dead, startDistance: 0.125 * L - speed * 240)
    }
}
