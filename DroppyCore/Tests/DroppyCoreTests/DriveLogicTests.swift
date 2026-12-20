import XCTest
@testable import DroppyCore

/// End-to-end checks of the prediction pipeline: tiles -> index -> profile -> alerts.
final class DriveLogicTests: XCTestCase {
    /// Simulates driving the Denver -> Telluride demo route second by second and
    /// checks that every dead stretch is predicted and warned about exactly once
    /// per lead time, at the right moment.
    func testSimulatedDriveWarnsAheadOfEveryDeadStretch() {
        let drive = SimulatedDrive.denverToTelluride(speed: 29)
        let index = CoverageIndex(carrier: .verizon)
        drive.syntheticTiles(carrier: .verizon).forEach(index.insert)

        var planner = AlertPlanner()
        var warnings: [(at: Double, w: DeadZoneWarning)] = []
        var profile = CoverageProfile.empty
        var t: TimeInterval = 0
        while true {
            let fix = drive.fix(at: t)
            if fix.finished { break }
            if t.truncatingRemainder(dividingBy: 5) == 0 {
                profile = CoverageProfile.build(route: drive.route, from: fix.distance, horizon: 40_000, estimate: index.estimate(cell:))
            }
            for case .deadZoneAhead(let w) in planner.evaluate(profile: profile, position: fix.distance, speed: fix.speed) {
                warnings.append((fix.distance, w))
            }
            t += 1
        }

        let early = warnings.filter { !$0.w.isFinal }
        let final = warnings.filter { $0.w.isFinal }
        XCTAssertEqual(final.count, drive.deadStretches.count, "one final warning per dead stretch")
        XCTAssertEqual(early.count, drive.deadStretches.count, "one early warning per dead stretch")

        for (stretch, f) in zip(drive.deadStretches, final) {
            // Final warning fires ~30 s (870 m) before the real edge, give or take a cell.
            let leadMeters = stretch.lowerBound - f.at
            XCTAssertEqual(leadMeters, 30 * 29, accuracy: 250)
            // Predicted length is close to the real one.
            XCTAssertEqual(f.w.lengthMeters, stretch.upperBound - stretch.lowerBound, accuracy: 400)
            XCTAssertFalse(f.w.confirmedByDrives)
        }
    }

    func testZonesMergeAcrossShortGapsAndIgnoreBlips() {
        let route = RoutePath(points: [Coordinate(latitude: 39, longitude: -106), Coordinate(latitude: 39, longitude: -105.8)])
        // Dead 2000-4000 m, a 200 m good gap, dead 4200-5000 m; a 60 m blip at 10 km.
        func estimate(_ cell: String) -> CoverageEstimate {
            let d = route.project(Geohash.center(cell)!)!.distanceAlong
            let dead = (2_000..<4_000).contains(d) || (4_200..<5_000).contains(d) || (10_000..<10_060).contains(d)
            return CoverageEstimate(probability: dead ? 0.1 : 0.95, state: dead ? .dead : .good, passes: 0, claim: nil, rttMs: nil)
        }
        let profile = CoverageProfile.build(route: route, from: 0, horizon: 15_000, estimate: estimate)
        XCTAssertEqual(profile.deadZones.count, 1)
        XCTAssertEqual(profile.deadZones[0].start, 2_000, accuracy: 160)
        XCTAssertEqual(profile.deadZones[0].end, 5_000, accuracy: 160)
    }

    func testJumpingStraightInsideFinalWindowFiresOnlyFinalAndBackOnline() {
        let zone = DeadZone(start: 1_000, end: 3_000, meanProbability: 0.1, maxPasses: 3)
        let profile = CoverageProfile(origin: 0, end: 10_000, slices: [], deadZones: [zone])
        var planner = AlertPlanner()

        let alerts = planner.evaluate(profile: profile, position: 500, speed: 25) // 20 s away
        XCTAssertEqual(alerts.count, 1)
        guard case .deadZoneAhead(let w)? = alerts.first else { return XCTFail() }
        XCTAssertTrue(w.isFinal)
        XCTAssertTrue(w.confirmedByDrives)
        XCTAssertEqual(w.durationSeconds, 80, accuracy: 0.1)

        // Zone edge shifts by 100 m after new data: still the same zone, no repeat.
        let shifted = CoverageProfile(origin: 0, end: 10_000, slices: [], deadZones: [DeadZone(start: 1_100, end: 3_000, meanProbability: 0.1, maxPasses: 3)])
        XCTAssertTrue(planner.evaluate(profile: shifted, position: 600, speed: 25).isEmpty)

        let t0 = Date()
        XCTAssertNil(planner.connectivityChanged(isOnline: false, at: t0))
        XCTAssertNil(planner.connectivityChanged(isOnline: false, at: t0.addingTimeInterval(10)), "repeat offline keeps first start")
        XCTAssertEqual(planner.connectivityChanged(isOnline: true, at: t0.addingTimeInterval(95)), .backOnline(offlineFor: 95))
        XCTAssertNil(planner.connectivityChanged(isOnline: false, at: t0.addingTimeInterval(100)))
        XCTAssertNil(planner.connectivityChanged(isOnline: true, at: t0.addingTimeInterval(110)), "short blips aren't announced")
    }

    func testRouteMatcherFollowsDirectionOfTravel() {
        let path = RoutePath(points: (0...100).map { Coordinate(latitude: 39, longitude: -106 + Double($0) * 0.002) })
        let trip = LearnedTrip(id: UUID(), endedAt: Date(), path: path, destinationName: "East")
        let matcher = RouteMatcher()
        let here = Coordinate(latitude: 39.0002, longitude: -105.95)
        let behind = [Coordinate(latitude: 39, longitude: -105.96), Coordinate(latitude: 39, longitude: -105.955)]

        let eastbound = matcher.match(position: here, course: 90, recent: behind, trips: [trip])
        XCTAssertNotNil(eastbound)
        XCTAssertEqual(eastbound!.progress, path.project(here)!.distanceAlong, accuracy: 1)

        XCTAssertNil(matcher.match(position: here, course: 270, recent: behind.reversed(), trips: [trip]),
                     "same road, opposite direction: the learned trip says nothing about what's ahead")
    }
}
