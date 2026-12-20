import Foundation

/// Keeps the ends of every trip off the shared map, so uploads never reveal where
/// someone lives or works. Samples within `radius` of a trip's start or end stay
/// on the phone.
public struct PrivacyFilter: Sendable, Equatable {
    public var radius: Double = 400

    public init(radius: Double = 400) { self.radius = radius }

    public enum Decision: Sendable, Equatable { case upload, hold, keepLocal }

    /// - Parameters:
    ///   - current: where the phone is now (trip ongoing), or nil once it has ended.
    ///   - tripEnd: where the trip ended, once it has.
    public func decide(_ sample: Coordinate, tripStart: Coordinate?, current: Coordinate?, tripEnd: Coordinate?) -> Decision {
        if let tripStart, Geo.distance(sample, tripStart) < radius { return .keepLocal }
        if let tripEnd { return Geo.distance(sample, tripEnd) < radius ? .keepLocal : .upload }
        // Still driving: wait until we've moved away, in case the trip ends here.
        guard let current else { return .hold }
        return Geo.distance(sample, current) >= radius ? .upload : .hold
    }
}

/// A past drive, used to predict the road ahead when no destination is set.
public struct LearnedTrip: Sendable {
    public let id: UUID
    public let endedAt: Date
    public let path: RoutePath
    public let destinationName: String?

    public init(id: UUID, endedAt: Date, path: RoutePath, destinationName: String?) {
        self.id = id
        self.endedAt = endedAt
        self.path = path
        self.destinationName = destinationName
    }
}

public struct RouteMatch: Sendable {
    public let trip: LearnedTrip
    public let progress: Double
}

/// Matches the current position and recent breadcrumbs against past drives, so
/// that a road you've driven before gets warnings without entering a destination.
public struct RouteMatcher: Sendable {
    public var maxDistance = 60.0
    public var maxHeadingDelta = 40.0
    /// Need at least this much known road ahead to be useful.
    public var minRemaining = 3_000.0

    public init() {}

    /// - Parameter recent: breadcrumbs from the last ~1 km, oldest first.
    public func match(position: Coordinate, course: Double?, recent: [Coordinate], trips: [LearnedTrip]) -> RouteMatch? {
        var best: (match: RouteMatch, score: Double)?
        for trip in trips {
            guard let box = trip.path.bounds?.expanded(by: maxDistance), box.contains(position),
                  let here = trip.path.project(position), here.crossTrack <= maxDistance,
                  trip.path.length - here.distanceAlong >= minRemaining else { continue }
            if let course, Geo.angleDifference(course, trip.path.bearing(at: here.distanceAlong)) > maxHeadingDelta {
                continue
            }
            // Breadcrumbs must follow the trip in the same direction, which rules out
            // the other side of a fork and the same road driven the other way.
            var lastAlong = -Double.infinity
            var consistent = true
            for crumb in recent {
                guard let p = trip.path.project(crumb, window: max(0, here.distanceAlong - 3_000)...here.distanceAlong + 50),
                      p.crossTrack <= maxDistance, p.distanceAlong >= lastAlong - 30 else {
                    consistent = false
                    break
                }
                lastAlong = p.distanceAlong
            }
            guard consistent else { continue }
            // Prefer close matches; break ties toward the most recent drive.
            let ageDays = max(0, -trip.endedAt.timeIntervalSinceNow / 86_400)
            let score = here.crossTrack + ageDays * 0.5
            if best == nil || score < best!.score {
                best = (RouteMatch(trip: trip, progress: here.distanceAlong), score)
            }
        }
        return best?.match
    }
}

/// Smoothed speed for ETAs. GPS speed is noisy and drops to zero in tunnels and
/// at lights; an exponential moving average keeps ETAs steady.
public struct SpeedEstimator: Sendable {
    public var timeConstant: TimeInterval = 20
    public private(set) var value: Double = 0
    private var lastTime: Date?

    public init() {}

    public mutating func add(speed: Double, at time: Date) {
        guard speed >= 0, speed.isFinite else { return }
        guard let last = lastTime else {
            value = speed
            lastTime = time
            return
        }
        let dt = max(0, time.timeIntervalSince(last))
        let alpha = 1 - exp(-dt / timeConstant)
        value += alpha * (speed - value)
        lastTime = time
    }

    public mutating func reset() {
        value = 0
        lastTime = nil
    }
}

/// Running totals for a drive.
public struct TripStats: Codable, Sendable, Equatable {
    public var distance: Double = 0
    public var offlineSeconds: TimeInterval = 0
    public var drops: Int = 0
    public var longestOutage: TimeInterval = 0
    public var samples: Int = 0

    public init() {}
}
