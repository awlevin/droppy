import XCTest
@testable import DroppyCore

/// Checks the pieces that must agree byte-for-byte with the server (docs/API.md).
final class ContractTests: XCTestCase {
    func testGeohashMatchesReferenceVectors() {
        // Reference values from the original geohash.org implementation.
        XCTAssertEqual(Geohash.encode(Coordinate(latitude: 57.64911, longitude: 10.40744), precision: 11), "u4pruydqqvj")
        XCTAssertEqual(Geohash.encode(Coordinate(latitude: 39.7392, longitude: -104.9903), precision: 7), "9xj64fk")
        let box = Geohash.bounds("9xj64fk")!
        XCTAssertTrue(box.contains(Coordinate(latitude: 39.7392, longitude: -104.9903)))

        // Cell <-> (tile, index) round trip, and index ordering per API.md.
        XCTAssertEqual(Geohash.indexInTile(cell: "9xj6400"), 0)
        XCTAssertEqual(Geohash.indexInTile(cell: "9xj64zz"), 1023)
        XCTAssertEqual(Geohash.index(suffix: "10"), 32)
        XCTAssertEqual(Geohash.cell(tile: "9xj64", index: Geohash.indexInTile(cell: "9xj64fk")!), "9xj64fk")
    }

    func testTileDecodingReadsBitmapAndCells() throws {
        // Cell index 5 = in-vehicle 5G (3), index 6 = none (0), index 7 = outdoor (1).
        var bitmap = [UInt8](repeating: 0b1010_1010, count: 256) // every cell = 2 (LTE)
        bitmap[1] = 0b0100_0011 // indices 4..7 -> [3, 0, 0, 1]
        let json = """
        {"carrier":"verizon","generatedAt":"2026-12-20T21:05:00Z","tiles":[
          {"tile":"9xj64","fcc":"\(Data(bitmap).base64EncodedString())","cells":[["05",4.731,3.902,180],["fk",1,0,null]]},
          {"tile":"9xj65","fcc":null,"cells":[]}
        ]}
        """
        let response = try JSONDecoder().decode(TilesResponse.self, from: Data(json.utf8))
        let tiles = response.tiles.compactMap { $0.coverageTile(carrier: response.carrier, fetchedAt: Date()) }
        XCTAssertEqual(tiles.count, 2)

        let t = tiles[0]
        XCTAssertEqual(t.claim(at: 4), .inVehicle5G)
        XCTAssertEqual(t.claim(at: 5), FCCClaim.none)
        XCTAssertEqual(t.claim(at: 7), .outdoorOnly)
        XCTAssertEqual(t.claim(at: 900), .inVehicleLTE)
        XCTAssertEqual(t.crowd[Geohash.index(suffix: "05")!], CellEvidence(passes: 4.731, ok: 3.902, rttMs: 180))
        XCTAssertNil(t.crowd[Geohash.index(suffix: "fk")!]?.rttMs)
        XCTAssertNil(tiles[1].claim(at: 0), "fcc:null means not imported, not 'no coverage'")
    }

    func testCoverageModelMatchesSpecTable() {
        let m = CoverageModel()
        // No data at all: unknown, not dead.
        XCTAssertEqual(m.estimate(claim: nil, crowd: nil, own: nil).state, .unknown)
        // FCC alone decides until real passes arrive.
        XCTAssertEqual(m.estimate(claim: FCCClaim.none, crowd: nil, own: nil).state, .dead)
        XCTAssertEqual(m.estimate(claim: .inVehicleLTE, crowd: nil, own: nil).state, .good)
        XCTAssertEqual(m.estimate(claim: .outdoorOnly, crowd: nil, own: nil).state, .spotty)
        // Three failed passes overturn an optimistic FCC claim: (1.8+0)/(2+3) = 0.36 -> spotty;
        // with own data weighted 1.5x, two own failures alone get there too.
        let threeFails = CellEvidence(passes: 3, ok: 0, rttMs: nil)
        XCTAssertEqual(m.estimate(claim: .inVehicleLTE, crowd: threeFails, own: nil).probability, 0.36, accuracy: 1e-9)
        let fourFails = CellEvidence(passes: 4, ok: 0, rttMs: nil)
        XCTAssertEqual(m.estimate(claim: .inVehicleLTE, crowd: fourFails, own: nil).state, .dead)
        XCTAssertEqual(m.estimate(claim: .inVehicleLTE, crowd: nil, own: CellEvidence(passes: 2, ok: 0, rttMs: nil)).probability,
                       1.8 / 5, accuracy: 1e-9)
        // Slow round trips make a connected cell spotty.
        XCTAssertEqual(m.estimate(claim: .inVehicleLTE, crowd: CellEvidence(passes: 2, ok: 2, rttMs: 2200), own: nil).state, .spotty)
    }

    func testUploadEncodingUsesExplicitNullsAndLowercaseIDs() throws {
        let s = ProbeSample(tripId: UUID(), carrier: .att, timestamp: Date(timeIntervalSince1970: 1_800_000_000.25),
                            coordinate: Coordinate(latitude: 39.1, longitude: -105.2), horizontalAccuracy: 5,
                            speed: -1, course: nil, outcome: .nopath, rttMs: 99, radio: nil, trigger: .path)
        let data = try JSONEncoder().encode(SampleUpload(deviceId: UUID(), app: "test", samples: [s]))
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let sample = (obj["samples"] as! [[String: Any]])[0]
        XCTAssertTrue(sample["speed"] is NSNull, "negative CoreLocation speed means unknown")
        XCTAssertTrue(sample["rttMs"] is NSNull, "rtt only for connected outcomes")
        XCTAssertEqual(sample["outcome"] as? String, "nopath")
        XCTAssertEqual(sample["t"] as? String, "2027-01-15T08:00:00.250Z")
        XCTAssertEqual(sample["id"] as? String, s.id.uuidString.lowercased())
    }
}
