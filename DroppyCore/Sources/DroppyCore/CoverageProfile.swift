import Foundation

/// A run of route with one coverage state, in absolute route meters.
public struct ProfileSlice: Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var state: CoverageState
    public var length: Double { end - start }
}

/// A stretch of route where calls are expected to drop.
public struct DeadZone: Sendable, Equatable, Identifiable {
    /// Absolute route meters.
    public var start: Double
    public var end: Double
    /// Mean probability of a working connection inside the zone.
    public var meanProbability: Double
    /// Most real passes behind any cell of the zone. 0 means FCC map only.
    public var maxPasses: Double

    public var length: Double { end - start }
    /// Stable-ish identity: start rounded to 100 m.
    public var id: Int { Int((start / 100).rounded()) }
    public var isConfirmedByDrives: Bool { maxPasses >= 1 }
}

public struct ZoneOptions: Sendable, Equatable {
    /// Dead stretches shorter than this are ignored. A single dead cell is ~120 m,
    /// about 5 s at highway speed; VoLTE calls usually ride out gaps that short,
    /// and lone cells are often GPS noise. 250 m is ~8-10 s at speed.
    public var minDeadLength = 250.0
    /// Dead stretches separated by less than this are merged into one zone.
    public var mergeGap = 300.0
    /// Sampling step along the route.
    public var step = 40.0

    public init() {}
}

/// Coverage along the route ahead of the driver.
public struct CoverageProfile: Sendable, Equatable {
    /// Route meters where the profile starts (the driver's position when built).
    public var origin: Double
    /// Route meters where it ends.
    public var end: Double
    public var slices: [ProfileSlice]
    public var deadZones: [DeadZone]

    public static let empty = CoverageProfile(origin: 0, end: 0, slices: [], deadZones: [])

    public init(origin: Double, end: Double, slices: [ProfileSlice], deadZones: [DeadZone]) {
        self.origin = origin
        self.end = end
        self.slices = slices
        self.deadZones = deadZones
    }

    public static func build(route: RoutePath, from origin: Double, horizon: Double,
                             options: ZoneOptions = ZoneOptions(),
                             estimate: (String) -> CoverageEstimate) -> CoverageProfile {
        let end = min(route.length, origin + horizon)
        guard route.points.count >= 2, end > origin else {
            return CoverageProfile(origin: origin, end: max(origin, end), slices: [], deadZones: [])
        }
        let points = route.samples(from: origin, to: end, spacing: options.step)

        // 1. Classify each step, reusing the previous estimate while in the same cell.
        var steps: [(d: Double, e: CoverageEstimate)] = []
        steps.reserveCapacity(points.count)
        var lastCell = "", lastEstimate = CoverageEstimate.unknown
        for (d, c) in points {
            let cell = Geohash.cell(for: c)
            if cell != lastCell {
                lastEstimate = estimate(cell)
                lastCell = cell
            }
            steps.append((d, lastEstimate))
        }

        // 2. Run-length encode into slices. Step i covers [d_i, d_{i+1}).
        var slices: [ProfileSlice] = []
        for i in steps.indices {
            let s = steps[i].d
            let e = i + 1 < steps.count ? steps[i + 1].d : end
            guard e > s else { continue }
            let state = steps[i].e.state
            if var last = slices.last, last.state == state {
                last.end = e
                slices[slices.count - 1] = last
            } else {
                slices.append(ProfileSlice(start: s, end: e, state: state))
            }
        }

        // 3. Dead runs -> zones, merging close neighbours and dropping blips.
        struct Acc { var start: Double; var end: Double; var pSum: Double; var n: Int; var maxPasses: Double }
        var zones: [Acc] = []
        for i in steps.indices where steps[i].e.state == .dead {
            let s = steps[i].d
            let e = i + 1 < steps.count ? steps[i + 1].d : end
            let est = steps[i].e
            if var last = zones.last, s - last.end <= options.mergeGap {
                last.end = e
                last.pSum += est.probability
                last.n += 1
                last.maxPasses = max(last.maxPasses, est.passes)
                zones[zones.count - 1] = last
            } else {
                zones.append(Acc(start: s, end: e, pSum: est.probability, n: 1, maxPasses: est.passes))
            }
        }
        let deadZones = zones
            .filter { $0.end - $0.start >= options.minDeadLength }
            .map { DeadZone(start: $0.start, end: $0.end, meanProbability: $0.pSum / Double($0.n), maxPasses: $0.maxPasses) }

        return CoverageProfile(origin: origin, end: end, slices: slices, deadZones: deadZones)
    }

    /// The zone containing `position`, if the driver is inside one.
    public func zone(containing position: Double) -> DeadZone? {
        deadZones.first { $0.start <= position && position < $0.end }
    }

    /// The first zone starting after `position`.
    public func nextZone(after position: Double) -> DeadZone? {
        deadZones.first { $0.start > position }
    }

    /// Distance from `position` to the nearest dead-zone boundary ahead (either
    /// edge), used to sample densely where edges are.
    public func distanceToNextEdge(from position: Double) -> Double? {
        var best: Double?
        for z in deadZones {
            for edge in [z.start, z.end] where edge > position {
                best = min(best ?? .infinity, edge - position)
            }
        }
        return best
    }

    /// Distance to the first stretch with no data at all, to sample it more.
    public func distanceToUnknown(from position: Double) -> Double? {
        slices.first { $0.state == .unknown && $0.end > position }.map { max(0, $0.start - position) }
    }

    /// Fraction-based summary for compact displays (Live Activity, timeline).
    /// Returns up to `maxSegments` segments covering [position, position + span].
    public func strip(from position: Double, span: Double, maxSegments: Int = 24) -> [StripSegment] {
        guard span > 0 else { return [] }
        let windowEnd = position + span
        var out: [StripSegment] = []
        for s in slices where s.end > position && s.start < windowEnd {
            let a = (max(s.start, position) - position) / span
            let b = (min(s.end, windowEnd) - position) / span
            guard b > a else { continue }
            out.append(StripSegment(from: a, to: b, state: s.state))
        }
        if let lastEnd = out.last?.to, lastEnd < 1, end < windowEnd {
            // Past the end of the route or horizon.
            out.append(StripSegment(from: lastEnd, to: 1, state: .unknown))
        }
        return StripSegment.simplify(out, maxSegments: maxSegments)
    }
}

/// A piece of a 0...1 coverage strip.
public struct StripSegment: Codable, Hashable, Sendable {
    public var from: Double
    public var to: Double
    public var state: CoverageState

    public init(from: Double, to: Double, state: CoverageState) {
        self.from = from
        self.to = to
        self.state = state
    }

    /// Merges the narrowest segments into their neighbours until `maxSegments`
    /// remain. Dead segments are never swallowed by non-dead ones.
    public static func simplify(_ input: [StripSegment], maxSegments: Int) -> [StripSegment] {
        var segs = input
        func mergeAdjacentSame() {
            var merged: [StripSegment] = []
            for s in segs {
                if var last = merged.last, last.state == s.state {
                    last.to = s.to
                    merged[merged.count - 1] = last
                } else {
                    merged.append(s)
                }
            }
            segs = merged
        }
        mergeAdjacentSame()
        while segs.count > max(1, maxSegments) {
            // Narrowest non-dead segment (dead ones stay visible).
            guard let i = segs.indices.filter({ segs[$0].state != .dead })
                .min(by: { (segs[$0].to - segs[$0].from) < (segs[$1].to - segs[$1].from) }) else { break }
            if i > 0 { segs[i - 1].to = segs[i].to } else if i + 1 < segs.count { segs[i + 1].from = segs[i].from }
            segs.remove(at: i)
            mergeAdjacentSame()
        }
        return segs
    }
}
