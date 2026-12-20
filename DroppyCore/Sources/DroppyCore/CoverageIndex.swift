import Foundation

/// In-memory coverage lookup for one carrier: downloaded tiles (FCC + crowd)
/// merged with this phone's own passes, with per-tile memoization.
///
/// Not thread-safe: own it from one actor (the app uses the main actor).
public final class CoverageIndex {
    public private(set) var carrier: Carrier
    public var model: CoverageModel { didSet { cache.removeAll() } }
    private var tiles: [String: CoverageTile] = [:]
    /// cell -> tripId -> counts
    private var ownPasses: [String: [UUID: PassCounts]] = [:]
    /// tile -> cell index -> estimate
    private var cache: [String: [Int: CoverageEstimate]] = [:]
    private let now: () -> Date

    public init(carrier: Carrier, model: CoverageModel = CoverageModel(), now: @escaping () -> Date = Date.init) {
        self.carrier = carrier
        self.model = model
        self.now = now
    }

    public var tileCount: Int { tiles.count }
    public func hasTile(_ id: String) -> Bool { tiles[id] != nil }
    public func tile(_ id: String) -> CoverageTile? { tiles[id] }

    /// Switching carriers drops everything; the caller reloads.
    public func reset(carrier: Carrier) {
        self.carrier = carrier
        tiles.removeAll()
        ownPasses.removeAll()
        cache.removeAll()
    }

    public func insert(_ tile: CoverageTile) {
        guard tile.carrier == carrier else { return }
        tiles[tile.id] = tile
        cache[tile.id] = nil
    }

    /// Merges own passes loaded from storage (e.g. for a tile's cells).
    public func mergeOwnPasses(_ passes: [String: [UUID: PassCounts]]) {
        for (cell, byTrip) in passes {
            ownPasses[cell, default: [:]].merge(byTrip) { _, new in new }
            invalidate(cell: cell)
        }
    }

    /// Updates own evidence live as samples are recorded during a drive.
    public func record(_ sample: ProbeSample) {
        guard sample.carrier == carrier, sample.isPreciseEnough else { return }
        let cell = sample.cell
        var counts = ownPasses[cell]?[sample.tripId] ?? PassCounts(lastSeen: sample.timestamp)
        counts.add(sample)
        ownPasses[cell, default: [:]][sample.tripId] = counts
        invalidate(cell: cell)
    }

    public func estimate(cell: String) -> CoverageEstimate {
        let tileID = String(cell.prefix(Geohash.tilePrecision))
        guard let index = Geohash.indexInTile(cell: cell) else { return .unknown }
        if let hit = cache[tileID]?[index] { return hit }
        let tile = tiles[tileID]
        let own = ownPasses[cell].flatMap { CellEvidence(passes: $0.values, now: now()) }
        let result = model.estimate(claim: tile?.claim(at: index), crowd: tile?.crowd[index], own: own)
        cache[tileID, default: [:]][index] = result
        return result
    }

    public func estimate(at coordinate: Coordinate) -> CoverageEstimate {
        estimate(cell: Geohash.cell(for: coordinate))
    }

    /// Every cell in loaded tiles (plus own-only cells) whose state isn't unknown,
    /// for drawing coverage on a map.
    public func knownCells(in box: GeoBox, limit: Int = 4000) -> [(cell: String, estimate: CoverageEstimate)] {
        var out: [(String, CoverageEstimate)] = []
        var seen = Set<String>()
        for (id, _) in tiles {
            guard let tb = Geohash.bounds(id), intersects(tb, box) else { continue }
            for index in 0..<Geohash.cellsPerTile {
                let cell = Geohash.cell(tile: id, index: index)
                guard let cb = Geohash.bounds(cell), box.contains(cb.center) else { continue }
                let e = estimate(cell: cell)
                if e.state != .unknown, e.state != .good || e.passes > 0 {
                    out.append((cell, e))
                    seen.insert(cell)
                    if out.count >= limit { return out }
                }
            }
        }
        for cell in ownPasses.keys where !seen.contains(cell) {
            guard let c = Geohash.center(cell), box.contains(c) else { continue }
            out.append((cell, estimate(cell: cell)))
            if out.count >= limit { break }
        }
        return out
    }

    private func intersects(_ a: GeoBox, _ b: GeoBox) -> Bool {
        a.minLatitude <= b.maxLatitude && b.minLatitude <= a.maxLatitude
            && a.minLongitude <= b.maxLongitude && b.minLongitude <= a.maxLongitude
    }

    private func invalidate(cell: String) {
        let tileID = String(cell.prefix(Geohash.tilePrecision))
        if let index = Geohash.indexInTile(cell: cell) { cache[tileID]?[index] = nil }
    }
}
