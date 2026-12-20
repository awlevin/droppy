import Foundation

public struct AlertSettings: Codable, Sendable, Equatable {
    /// How far ahead (in seconds of driving) to warn. Each zone gets at most one
    /// alert per lead time, and only the most urgent crossed one fires.
    public var leadTimes: [TimeInterval] = [180, 30]
    /// No timed alerts below this speed (m/s): ETAs are meaningless when stopped.
    public var minimumSpeed: Double = 4
    /// Announce "back in service" after an outage at least this long.
    public var backOnlineAfter: TimeInterval = 60
    public var announceBackOnline = true

    public init() {}

    public var sortedLeadTimes: [TimeInterval] { leadTimes.filter { $0 > 0 }.sorted(by: >) }
}

public enum DriveAlert: Sendable, Equatable {
    case deadZoneAhead(DeadZoneWarning)
    case backOnline(offlineFor: TimeInterval)
}

public struct DeadZoneWarning: Sendable, Equatable {
    public var zoneID: Int
    public var lead: TimeInterval
    public var secondsAway: TimeInterval
    public var metersAway: Double
    public var durationSeconds: TimeInterval
    public var lengthMeters: Double
    public var confirmedByDrives: Bool
    /// True for the final (shortest-lead) warning.
    public var isFinal: Bool
}

/// Decides when to warn about dead zones ahead. Pure state machine: feed it the
/// current profile, position and speed; it returns alerts to deliver now.
public struct AlertPlanner: Sendable {
    public var settings: AlertSettings

    /// Lead indices already fired, keyed by the zone's absolute start.
    private var fired: [(start: Double, leadIndex: Int)] = []
    private var offlineSince: Date?

    public init(settings: AlertSettings = AlertSettings()) {
        self.settings = settings
    }

    public mutating func reset() {
        fired.removeAll()
        offlineSince = nil
    }

    /// Zones are re-detected every few seconds and their edges can shift a little
    /// as data arrives, so a zone counts as "already warned" if a fired zone
    /// started within this many meters of it.
    static let matchTolerance = 400.0

    public mutating func evaluate(profile: CoverageProfile, position: Double, speed: Double) -> [DriveAlert] {
        fired.removeAll { $0.start < position - 2_000 }
        let leads = settings.sortedLeadTimes
        guard !leads.isEmpty, speed >= settings.minimumSpeed else { return [] }

        var alerts: [DriveAlert] = []
        for zone in profile.deadZones where zone.start > position {
            let meters = zone.start - position
            let seconds = meters / speed
            // Most urgent lead already crossed (highest index = shortest lead).
            guard let crossed = leads.lastIndex(where: { seconds <= $0 }) else { continue }
            let firedIndex = fired.last(where: { abs($0.start - zone.start) <= Self.matchTolerance })?.leadIndex ?? -1
            guard crossed > firedIndex else { continue }

            fired.removeAll { abs($0.start - zone.start) <= Self.matchTolerance }
            fired.append((zone.start, crossed))
            alerts.append(.deadZoneAhead(DeadZoneWarning(
                zoneID: zone.id,
                lead: leads[crossed],
                secondsAway: seconds,
                metersAway: meters,
                durationSeconds: zone.length / max(speed, 5),
                lengthMeters: zone.length,
                confirmedByDrives: zone.isConfirmedByDrives,
                isFinal: crossed == leads.count - 1
            )))
        }
        return alerts
    }

    /// Feed every connectivity change. Returns a "back online" alert when an
    /// outage long enough to matter ends.
    public mutating func connectivityChanged(isOnline: Bool, at time: Date) -> DriveAlert? {
        if !isOnline {
            if offlineSince == nil { offlineSince = time }
            return nil
        }
        guard let since = offlineSince else { return nil }
        offlineSince = nil
        let duration = time.timeIntervalSince(since)
        guard settings.announceBackOnline, duration >= settings.backOnlineAfter else { return nil }
        return .backOnline(offlineFor: duration)
    }

    public var currentOutageStart: Date? { offlineSince }
}
