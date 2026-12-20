import Foundation
import DroppyCore

public struct TripRecord: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var carrier: Carrier
    public var startedAt: Date
    public var endedAt: Date?
    public var destination: String?
    public var start: Coordinate
    public var end: Coordinate?
    public var stats: TripStats

    public init(id: UUID, carrier: Carrier, startedAt: Date, endedAt: Date? = nil, destination: String?,
                start: Coordinate, end: Coordinate? = nil, stats: TripStats = TripStats()) {
        self.id = id
        self.carrier = carrier
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.destination = destination
        self.start = start
        self.end = end
        self.stats = stats
    }
}

public enum UploadState: Int, Sendable {
    case pending = 0
    case uploaded = 1
    /// Kept on the phone for privacy (near a trip's start or end).
    case localOnly = 2
}

/// Everything Droppy keeps on the phone: trips, breadcrumbs, samples, the phone's
/// own per-cell pass counters (same shape as the server's), and a tile cache.
public actor DroppyStore {
    private let db: SQLiteConnection

    public init(path: String) throws {
        db = try SQLiteConnection(path: path)
        try db.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON;")
        try Self.migrate(db)
    }

    public static func inMemory() throws -> DroppyStore { try DroppyStore(path: ":memory:") }

    private static func migrate(_ db: SQLiteConnection) throws {
        if db.userVersion < 1 {
            try db.execute("""
            CREATE TABLE IF NOT EXISTS trips (
                id TEXT PRIMARY KEY,
                carrier TEXT NOT NULL,
                started_at REAL NOT NULL,
                ended_at REAL,
                destination TEXT,
                start_lat REAL NOT NULL, start_lon REAL NOT NULL,
                end_lat REAL, end_lon REAL,
                distance_m REAL NOT NULL DEFAULT 0,
                offline_s REAL NOT NULL DEFAULT 0,
                drops INTEGER NOT NULL DEFAULT 0,
                longest_outage_s REAL NOT NULL DEFAULT 0,
                sample_count INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE IF NOT EXISTS trip_points (
                trip_id TEXT NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
                seq INTEGER NOT NULL,
                lat REAL NOT NULL, lon REAL NOT NULL,
                t REAL NOT NULL,
                PRIMARY KEY (trip_id, seq)
            );
            CREATE TABLE IF NOT EXISTS samples (
                id TEXT PRIMARY KEY,
                trip_id TEXT NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
                carrier TEXT NOT NULL,
                t REAL NOT NULL,
                lat REAL NOT NULL, lon REAL NOT NULL,
                acc REAL NOT NULL,
                speed REAL, course REAL,
                outcome TEXT NOT NULL,
                rtt_ms INTEGER,
                radio TEXT,
                trigger TEXT NOT NULL,
                cell TEXT NOT NULL,
                upload_state INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS samples_trip ON samples(trip_id, t);
            CREATE INDEX IF NOT EXISTS samples_pending ON samples(upload_state, t);
            CREATE TABLE IF NOT EXISTS own_passes (
                trip_id TEXT NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
                cell TEXT NOT NULL,
                carrier TEXT NOT NULL,
                n_ok INTEGER NOT NULL DEFAULT 0,
                n_slow INTEGER NOT NULL DEFAULT 0,
                n_fail INTEGER NOT NULL DEFAULT 0,
                rtt_sum INTEGER NOT NULL DEFAULT 0,
                n_rtt INTEGER NOT NULL DEFAULT 0,
                last_t REAL NOT NULL,
                PRIMARY KEY (trip_id, cell)
            );
            CREATE INDEX IF NOT EXISTS own_passes_cell ON own_passes(carrier, cell);
            CREATE TABLE IF NOT EXISTS tile_cache (
                tile TEXT NOT NULL,
                carrier TEXT NOT NULL,
                fetched_at REAL NOT NULL,
                payload BLOB NOT NULL,
                PRIMARY KEY (tile, carrier)
            );
            """)
            db.userVersion = 1
        }
    }

    // MARK: Trips

    public func startTrip(_ trip: TripRecord) throws {
        try db.run("""
            INSERT INTO trips (id, carrier, started_at, destination, start_lat, start_lon)
            VALUES (?, ?, ?, ?, ?, ?)
            """, [trip.id, trip.carrier.rawValue, trip.startedAt, trip.destination,
                  trip.start.latitude, trip.start.longitude])
    }

    /// Sets the start point once the first GPS fix arrives.
    public func updateTripStart(id: UUID, start: Coordinate) throws {
        try db.run("UPDATE trips SET start_lat = ?, start_lon = ? WHERE id = ?", [start.latitude, start.longitude, id])
    }

    public func updateTrip(id: UUID, destination: String?, stats: TripStats) throws {
        try db.run("""
            UPDATE trips SET destination = ?, distance_m = ?, offline_s = ?, drops = ?,
                longest_outage_s = ?, sample_count = ? WHERE id = ?
            """, [destination, stats.distance, stats.offlineSeconds, stats.drops,
                  stats.longestOutage, stats.samples, id])
    }

    public func endTrip(id: UUID, at time: Date, end: Coordinate?, stats: TripStats) throws {
        try db.run("""
            UPDATE trips SET ended_at = ?, end_lat = ?, end_lon = ?, distance_m = ?, offline_s = ?,
                drops = ?, longest_outage_s = ?, sample_count = ? WHERE id = ?
            """, [time, end?.latitude, end?.longitude, stats.distance, stats.offlineSeconds,
                  stats.drops, stats.longestOutage, stats.samples, id])
    }

    /// Trips that were never ended (the app was killed mid-drive).
    public func unfinishedTrips() throws -> [TripRecord] {
        try db.query("SELECT \(Self.tripColumns) FROM trips WHERE ended_at IS NULL ORDER BY started_at", [], Self.trip)
    }

    public func trips(limit: Int = 100) throws -> [TripRecord] {
        try db.query("SELECT \(Self.tripColumns) FROM trips ORDER BY started_at DESC LIMIT ?", [limit], Self.trip)
    }

    public func trip(id: UUID) throws -> TripRecord? {
        try db.query("SELECT \(Self.tripColumns) FROM trips WHERE id = ?", [id], Self.trip).first
    }

    public func deleteTrip(id: UUID) throws {
        try db.run("DELETE FROM trips WHERE id = ?", [id])
    }

    private static let tripColumns = """
        id, carrier, started_at, ended_at, destination, start_lat, start_lon, end_lat, end_lon,
        distance_m, offline_s, drops, longest_outage_s, sample_count
        """

    private static func trip(_ r: SQLRow) -> TripRecord {
        var stats = TripStats()
        stats.distance = r.double(9)
        stats.offlineSeconds = r.double(10)
        stats.drops = r.int(11)
        stats.longestOutage = r.double(12)
        stats.samples = r.int(13)
        let end: Coordinate? = r.isNull(7) ? nil : Coordinate(latitude: r.double(7), longitude: r.double(8))
        return TripRecord(
            id: r.uuid(0) ?? UUID(),
            carrier: Carrier(rawValue: r.string(1)) ?? .other,
            startedAt: r.date(2),
            endedAt: r.optionalDate(3),
            destination: r.optionalString(4),
            start: Coordinate(latitude: r.double(5), longitude: r.double(6)),
            end: end,
            stats: stats
        )
    }

    // MARK: Breadcrumbs

    public func appendTripPoint(tripId: UUID, seq: Int, coordinate: Coordinate, at time: Date) throws {
        try db.run("INSERT OR REPLACE INTO trip_points (trip_id, seq, lat, lon, t) VALUES (?, ?, ?, ?, ?)",
                   [tripId, seq, coordinate.latitude, coordinate.longitude, time])
    }

    public func tripPoints(tripId: UUID) throws -> [Coordinate] {
        try db.query("SELECT lat, lon FROM trip_points WHERE trip_id = ? ORDER BY seq", [tripId]) {
            Coordinate(latitude: $0.double(0), longitude: $0.double(1))
        }
    }

    /// Past drives long enough to be worth matching against.
    public func learnedTrips(minDistance: Double = 5_000, limit: Int = 60) throws -> [LearnedTrip] {
        let rows = try db.query("""
            SELECT id, ended_at, destination FROM trips
            WHERE ended_at IS NOT NULL AND distance_m >= ? ORDER BY ended_at DESC LIMIT ?
            """, [minDistance, limit]) { ($0.uuid(0), $0.date(1), $0.optionalString(2)) }
        return try rows.compactMap { row in
            guard let id = row.0 else { return nil }
            let path = RoutePath(points: try tripPoints(tripId: id))
            return path.isEmpty ? nil : LearnedTrip(id: id, endedAt: row.1, path: path, destinationName: row.2)
        }
    }

    // MARK: Samples

    /// Stores a sample and folds it into the phone's own pass counters.
    /// Re-inserting a known sample id is a no-op.
    @discardableResult
    public func insert(_ s: ProbeSample) throws -> Bool {
        try db.transaction {
            let cell = s.cell
            let inserted = try db.run("""
                INSERT OR IGNORE INTO samples
                    (id, trip_id, carrier, t, lat, lon, acc, speed, course, outcome, rtt_ms, radio, trigger, cell)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [s.id, s.tripId, s.carrier.rawValue, s.timestamp, s.coordinate.latitude,
                      s.coordinate.longitude, s.horizontalAccuracy, s.speed, s.course, s.outcome.rawValue,
                      s.rttMs, s.radio, s.trigger.rawValue, cell]) > 0
            guard inserted, s.isPreciseEnough else { return inserted }
            let ok = s.outcome == .ok ? 1 : 0
            let slow = s.outcome == .slow ? 1 : 0
            let fail = s.outcome.isConnected ? 0 : 1
            let rtt = s.outcome.isConnected ? (s.rttMs ?? 0) : 0
            let nRtt = s.outcome.isConnected && s.rttMs != nil ? 1 : 0
            try db.run("""
                INSERT INTO own_passes (trip_id, cell, carrier, n_ok, n_slow, n_fail, rtt_sum, n_rtt, last_t)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (trip_id, cell) DO UPDATE SET
                    n_ok = n_ok + excluded.n_ok,
                    n_slow = n_slow + excluded.n_slow,
                    n_fail = n_fail + excluded.n_fail,
                    rtt_sum = rtt_sum + excluded.rtt_sum,
                    n_rtt = n_rtt + excluded.n_rtt,
                    last_t = MAX(last_t, excluded.last_t)
                """, [s.tripId, cell, s.carrier.rawValue, ok, slow, fail, rtt, nRtt, s.timestamp])
            return inserted
        }
    }

    private static let sampleColumns = """
        id, trip_id, carrier, t, lat, lon, acc, speed, course, outcome, rtt_ms, radio, trigger
        """

    private static func sample(_ r: SQLRow) -> ProbeSample? {
        guard let id = r.uuid(0), let trip = r.uuid(1),
              let carrier = Carrier(rawValue: r.string(2)),
              let outcome = ProbeOutcome(rawValue: r.string(9)),
              let trigger = ProbeTrigger(rawValue: r.string(12)) else { return nil }
        return ProbeSample(id: id, tripId: trip, carrier: carrier, timestamp: r.date(3),
                           coordinate: Coordinate(latitude: r.double(4), longitude: r.double(5)),
                           horizontalAccuracy: r.double(6), speed: r.optionalDouble(7), course: r.optionalDouble(8),
                           outcome: outcome, rttMs: r.optionalInt(10), radio: r.optionalString(11), trigger: trigger)
    }

    public func samples(tripId: UUID) throws -> [ProbeSample] {
        try db.query("SELECT \(Self.sampleColumns) FROM samples WHERE trip_id = ? ORDER BY t", [tripId], Self.sample)
            .compactMap { $0 }
    }

    public func pendingSamples(limit: Int = 500) throws -> [ProbeSample] {
        try db.query("SELECT \(Self.sampleColumns) FROM samples WHERE upload_state = 0 ORDER BY t LIMIT ?",
                     [limit], Self.sample).compactMap { $0 }
    }

    public func pendingCount() throws -> Int {
        try db.query("SELECT COUNT(*) FROM samples WHERE upload_state = 0") { $0.int(0) }.first ?? 0
    }

    public func mark(_ ids: [UUID], as state: UploadState) throws {
        guard !ids.isEmpty else { return }
        try db.transaction {
            for id in ids {
                try db.run("UPDATE samples SET upload_state = ? WHERE id = ?", [state.rawValue, id])
            }
        }
    }

    // MARK: Own evidence

    /// The phone's own passes for every cell in a tile: cell -> trip -> counts.
    public func ownPasses(tile: String, carrier: Carrier) throws -> [String: [UUID: PassCounts]] {
        var out: [String: [UUID: PassCounts]] = [:]
        _ = try db.query("""
            SELECT cell, trip_id, n_ok, n_slow, n_fail, rtt_sum, n_rtt, last_t FROM own_passes
            WHERE carrier = ? AND cell >= ? AND cell < ?
            """, [carrier.rawValue, tile, Geohash.upperBound(prefix: tile)]) { r -> Void in
            guard let trip = r.uuid(1) else { return }
            out[r.string(0), default: [:]][trip] = PassCounts(
                ok: r.int(2), slow: r.int(3), fail: r.int(4), rttSum: r.int(5), rttCount: r.int(6), lastSeen: r.date(7))
        }
        return out
    }

    /// Tiles where this phone has its own data (to load even without a route).
    public func ownTiles(carrier: Carrier, near box: GeoBox) throws -> [String] {
        let cells = try db.query("SELECT DISTINCT substr(cell, 1, 5) FROM own_passes WHERE carrier = ?",
                                 [carrier.rawValue]) { $0.string(0) }
        return cells.filter { Geohash.center($0).map(box.contains) ?? false }
    }

    // MARK: Tile cache

    public func cachedTile(_ tile: String, carrier: Carrier) throws -> (payload: Data, fetchedAt: Date)? {
        try db.query("SELECT payload, fetched_at FROM tile_cache WHERE tile = ? AND carrier = ?",
                     [tile, carrier.rawValue]) { ($0.data(0), $0.date(1)) }.first
    }

    public func saveTile(_ tile: String, carrier: Carrier, payload: Data, fetchedAt: Date) throws {
        try db.run("INSERT OR REPLACE INTO tile_cache (tile, carrier, fetched_at, payload) VALUES (?, ?, ?, ?)",
                   [tile, carrier.rawValue, fetchedAt, payload])
    }

    public func pruneTileCache(olderThan date: Date) throws {
        try db.run("DELETE FROM tile_cache WHERE fetched_at < ?", [date])
    }

    // MARK: Housekeeping

    public struct Totals: Sendable, Equatable {
        public var trips: Int
        public var samples: Int
        public var pending: Int
        public var cells: Int
    }

    public func totals() throws -> Totals {
        try db.query("""
            SELECT (SELECT COUNT(*) FROM trips), (SELECT COUNT(*) FROM samples),
                   (SELECT COUNT(*) FROM samples WHERE upload_state = 0),
                   (SELECT COUNT(DISTINCT cell) FROM own_passes)
            """) { Totals(trips: $0.int(0), samples: $0.int(1), pending: $0.int(2), cells: $0.int(3)) }.first
            ?? Totals(trips: 0, samples: 0, pending: 0, cells: 0)
    }

    public func deleteEverything() throws {
        try db.execute("DELETE FROM samples; DELETE FROM own_passes; DELETE FROM trip_points; DELETE FROM trips; DELETE FROM tile_cache;")
    }
}
