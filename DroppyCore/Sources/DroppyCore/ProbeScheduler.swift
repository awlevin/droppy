import Foundation

public struct ProbeSchedulerConfig: Codable, Sendable, Equatable {
    /// Normal cadence while driving. At 75 mph that's a sample every ~670 m.
    public var baseInterval: TimeInterval = 20
    /// Near a dead-zone edge, or right after a failure: every ~130 m at 75 mph.
    public var edgeInterval: TimeInterval = 3
    /// While offline. These samples need no network (no path = no attempt).
    public var offlineInterval: TimeInterval = 5
    /// Approaching road nobody has measured yet.
    public var exploreInterval: TimeInterval = 8
    /// Below `slowSpeed` (traffic, stopped) the map barely changes.
    public var stationaryInterval: TimeInterval = 60
    public var slowSpeed: Double = 3
    /// "Near an edge" means within this many seconds of driving...
    public var edgeWindowSeconds: TimeInterval = 60
    /// ...or this many meters, whichever is larger.
    public var edgeWindowMeters: Double = 1_200
    public var recentFailureWindow: TimeInterval = 30

    public init() {}
}

public struct ProbeContext: Sendable, Equatable {
    public var isOnline: Bool
    public var speed: Double
    public var secondsSinceLastFailure: TimeInterval?
    public var distanceToNextEdge: Double?
    public var distanceToUnknown: Double?

    public init(isOnline: Bool, speed: Double, secondsSinceLastFailure: TimeInterval?,
                distanceToNextEdge: Double?, distanceToUnknown: Double?) {
        self.isOnline = isOnline
        self.speed = speed
        self.secondsSinceLastFailure = secondsSinceLastFailure
        self.distanceToNextEdge = distanceToNextEdge
        self.distanceToUnknown = distanceToUnknown
    }
}

/// Adaptive sampling: sparse on known-good road, dense around dead-zone edges so
/// that every pass sharpens where coverage starts and stops.
public enum ProbeScheduler {
    public static func next(for ctx: ProbeContext, config c: ProbeSchedulerConfig) -> (interval: TimeInterval, trigger: ProbeTrigger) {
        if !ctx.isOnline { return (c.offlineInterval, .edge) }
        if let s = ctx.secondsSinceLastFailure, s <= c.recentFailureWindow { return (c.edgeInterval, .edge) }
        let window = max(c.edgeWindowMeters, ctx.speed * c.edgeWindowSeconds)
        if let d = ctx.distanceToNextEdge, d <= window { return (c.edgeInterval, .edge) }
        if ctx.speed < c.slowSpeed { return (c.stationaryInterval, .scheduled) }
        if let d = ctx.distanceToUnknown, d <= window { return (c.exploreInterval, .edge) }
        return (c.baseInterval, .scheduled)
    }
}
