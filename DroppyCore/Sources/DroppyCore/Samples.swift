import Foundation

/// The host network a phone is on. MVNOs report their host (see `mvnoHint`).
public enum Carrier: String, CaseIterable, Codable, Sendable, Identifiable {
    case verizon, att, tmobile, uscellular, other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .verizon: return "Verizon"
        case .att: return "AT&T"
        case .tmobile: return "T-Mobile"
        case .uscellular: return "UScellular"
        case .other: return "Other"
        }
    }

    /// Prepaid brands that ride on this network, to help people pick correctly.
    public var mvnoHint: String? {
        switch self {
        case .verizon: return "Also Visible, Total Wireless, Xfinity, Spectrum, Straight Talk"
        case .att: return "Also Cricket, Consumer Cellular, H2O, Red Pocket"
        case .tmobile: return "Also Mint, Metro, Google Fi, US Mobile"
        case .uscellular: return nil
        case .other: return nil
        }
    }
}

/// Result of one connectivity check. See docs/API.md.
public enum ProbeOutcome: String, Codable, Sendable, CaseIterable {
    /// Cellular TCP connect succeeded in <= 1500 ms.
    case ok
    /// Connected, but slowly (> 1500 ms). Calls likely to break up.
    case slow
    /// The cellular path claimed to be up but the connect timed out.
    case fail
    /// No cellular data path at all.
    case nopath

    public var okCredit: Double {
        switch self {
        case .ok: return 1
        case .slow: return 0.5
        case .fail, .nopath: return 0
        }
    }

    public var isConnected: Bool { self == .ok || self == .slow }

    public static let slowThresholdMs = 1500

    public static func classify(rttMs: Int) -> ProbeOutcome { rttMs > slowThresholdMs ? .slow : .ok }
}

public enum ProbeTrigger: String, Codable, Sendable {
    /// Regular cadence.
    case scheduled
    /// Dense sampling near a known or suspected dead-zone edge.
    case edge
    /// The cellular path just changed state; marks an edge precisely.
    case path
}

public struct ProbeSample: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var tripId: UUID
    public var carrier: Carrier
    public var timestamp: Date
    public var coordinate: Coordinate
    public var horizontalAccuracy: Double
    public var speed: Double?
    public var course: Double?
    public var outcome: ProbeOutcome
    public var rttMs: Int?
    public var radio: String?
    public var trigger: ProbeTrigger

    public init(id: UUID = UUID(), tripId: UUID, carrier: Carrier, timestamp: Date, coordinate: Coordinate,
                horizontalAccuracy: Double, speed: Double?, course: Double?, outcome: ProbeOutcome,
                rttMs: Int?, radio: String?, trigger: ProbeTrigger) {
        self.id = id
        self.tripId = tripId
        self.carrier = carrier
        self.timestamp = timestamp
        self.coordinate = coordinate
        self.horizontalAccuracy = horizontalAccuracy
        self.speed = speed
        self.course = course
        self.outcome = outcome
        self.rttMs = rttMs
        self.radio = radio
        self.trigger = trigger
    }

    public var cell: String { Geohash.cell(for: coordinate) }

    /// Samples with poor GPS can't be pinned to a 150 m cell; the server rejects
    /// anything over 100 m, and we're stricter for our own map.
    public var isPreciseEnough: Bool { horizontalAccuracy >= 0 && horizontalAccuracy <= 65 }
}

/// Counters for one pass (one trip through one cell). Mirrors the server's
/// `trip_cells` row so local and crowd evidence are computed identically.
public struct PassCounts: Codable, Sendable, Equatable {
    public var ok = 0
    public var slow = 0
    public var fail = 0
    public var rttSum = 0
    public var rttCount = 0
    public var lastSeen: Date

    public init(ok: Int = 0, slow: Int = 0, fail: Int = 0, rttSum: Int = 0, rttCount: Int = 0, lastSeen: Date) {
        self.ok = ok
        self.slow = slow
        self.fail = fail
        self.rttSum = rttSum
        self.rttCount = rttCount
        self.lastSeen = lastSeen
    }

    public mutating func add(_ s: ProbeSample) {
        switch s.outcome {
        case .ok: ok += 1
        case .slow: slow += 1
        case .fail, .nopath: fail += 1
        }
        if s.outcome.isConnected, let rtt = s.rttMs {
            rttSum += rtt
            rttCount += 1
        }
        lastSeen = max(lastSeen, s.timestamp)
    }

    public var total: Int { ok + slow + fail }

    /// Share of this pass that was connected, with slow counting half.
    public var fraction: Double {
        total > 0 ? (Double(ok) + 0.5 * Double(slow)) / Double(total) : 0
    }
}

/// Recency-weighted evidence for one cell, in "passes".
public struct CellEvidence: Codable, Sendable, Equatable {
    public var passes: Double
    public var ok: Double
    public var rttMs: Double?

    public init(passes: Double, ok: Double, rttMs: Double?) {
        self.passes = passes
        self.ok = ok
        self.rttMs = rttMs
    }

    public static let halfLifeDays = 180.0

    public static func recencyWeight(lastSeen: Date, now: Date) -> Double {
        let ageDays = max(0, now.timeIntervalSince(lastSeen) / 86_400)
        return pow(0.5, ageDays / halfLifeDays)
    }

    /// Folds passes into evidence exactly like the server does (docs/API.md).
    public init?<S: Sequence>(passes list: S, now: Date) where S.Element == PassCounts {
        var passes = 0.0, ok = 0.0, rttSum = 0, rttCount = 0
        for p in list where p.total > 0 {
            let w = CellEvidence.recencyWeight(lastSeen: p.lastSeen, now: now)
            passes += w
            ok += w * p.fraction
            rttSum += p.rttSum
            rttCount += p.rttCount
        }
        guard passes > 0 else { return nil }
        self.init(passes: passes, ok: ok, rttMs: rttCount > 0 ? Double(rttSum) / Double(rttCount) : nil)
    }
}
