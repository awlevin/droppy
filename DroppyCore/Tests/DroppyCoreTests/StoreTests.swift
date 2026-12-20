import XCTest
import DroppyCore
@testable import DroppyStore

final class StoreTests: XCTestCase {
    /// The phone's own pass counters must match the server's aggregation rules,
    /// and re-recording a sample must never double count.
    func testSamplesFoldIntoOwnPassesWithoutDoubleCounting() async throws {
        let store = try DroppyStore.inMemory()
        let trip = UUID()
        let here = Coordinate(latitude: 38.4966, longitude: -106.3254)
        try await store.startTrip(TripRecord(id: trip, carrier: .tmobile, startedAt: Date(), destination: nil, start: here))

        func sample(_ outcome: ProbeOutcome, rtt: Int?, acc: Double = 5) -> ProbeSample {
            ProbeSample(tripId: trip, carrier: .tmobile, timestamp: Date(), coordinate: here, horizontalAccuracy: acc,
                        speed: 25, course: 270, outcome: outcome, rttMs: rtt, radio: "LTE", trigger: .edge)
        }
        let ok = sample(.ok, rtt: 100)
        try await store.insert(ok)
        let again = try await store.insert(ok)
        XCTAssertFalse(again)
        try await store.insert(sample(.slow, rtt: 2_100))
        try await store.insert(sample(.nopath, rtt: nil))
        try await store.insert(sample(.fail, rtt: nil, acc: 300)) // too imprecise for the map, still stored

        let tile = String(Geohash.cell(for: here).prefix(5))
        let passes = try await store.ownPasses(tile: tile, carrier: .tmobile)
        let counts = try XCTUnwrap(passes[Geohash.cell(for: here)]?[trip])
        XCTAssertEqual([counts.ok, counts.slow, counts.fail], [1, 1, 1])
        XCTAssertEqual(counts.fraction, 0.5, accuracy: 1e-9)

        let evidence = try XCTUnwrap(CellEvidence(passes: [counts], now: Date()))
        XCTAssertEqual(evidence.passes, 1, accuracy: 1e-6)
        XCTAssertEqual(evidence.rttMs, 1_100)

        // Upload bookkeeping.
        let pending = try await store.pendingSamples()
        XCTAssertEqual(pending.count, 4)
        try await store.mark(pending.prefix(3).map(\.id), as: .uploaded)
        let remaining = try await store.pendingCount()
        XCTAssertEqual(remaining, 1)

        // Other carriers' data stays separate.
        let other = try await store.ownPasses(tile: tile, carrier: .verizon)
        XCTAssertTrue(other.isEmpty)
    }
}
