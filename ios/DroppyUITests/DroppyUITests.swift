import CoreLocation
import XCTest

/// Click-through tests run on CI. Screenshots are kept as attachments so every run can be
/// reviewed screen by screen; the assertions only cover what would make the app useless.
final class DroppyUITests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = true
    }

    func testOnboardingAndTabs() {
        let app = XCUIApplication()
        app.resetAuthorizationStatus(for: .location)
        app.launchArguments = ["-resetData"]
        app.launch()

        let next = app.buttons["onboarding.continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 15), "Onboarding did not appear")
        snap("onboarding-1-welcome")
        next.tap()

        let verizon = app.buttons["carrier.verizon"]
        XCTAssertTrue(verizon.waitForExistence(timeout: 5), "Carrier picker did not appear")
        verizon.tap()
        snap("onboarding-2-carrier")
        next.tap()

        let allowLocation = app.buttons["permission.location"]
        XCTAssertTrue(allowLocation.waitForExistence(timeout: 5), "Permissions page did not appear")
        snap("onboarding-3-permissions")
        allowLocation.tap()
        acceptSystemAlerts()
        // Notification permission survives app resets, so this button may already read "Allowed".
        let allowNotifications = app.buttons["permission.notifications"]
        if allowNotifications.waitForExistence(timeout: 3) {
            allowNotifications.tap()
            acceptSystemAlerts()
        }
        snap("onboarding-4-permissions-granted")
        next.tap()

        XCTAssertTrue(app.buttons["idle.start"].waitForExistence(timeout: 5), "Drive tab did not appear after onboarding")
        snap("tab-drive")
        app.tabBars.buttons["Trips"].tap()
        snap("tab-trips")
        app.tabBars.buttons["Settings"].tap()
        snap("tab-settings-1")
        app.swipeUp()
        snap("tab-settings-2")
        app.swipeUp()
        snap("tab-settings-3")
    }

    /// The built-in Denver → Telluride demo at 8× speed: approach, early and final warnings,
    /// the dead zone itself, and coming back online.
    func testSimulatedDrive() {
        let app = XCUIApplication()
        app.launchArguments = ["-resetData", "-skipOnboarding", "-simulateDrive", "-simTimeScale", "8",
                               "-requestNotifications"]
        app.launch()
        acceptSystemAlerts(timeout: 8)

        let headline = element(app, "status.headline")
        XCTAssertTrue(headline.waitForExistence(timeout: 20), "Drive screen never showed a status")
        snap("drive-0-start")

        var timeline: [String] = []
        var lastKind = ""
        var lastLabel = ""
        var sawOffline = false
        var checkedLockScreen = false
        var banners: [String] = []
        let deadline = Date().addingTimeInterval(150)

        while Date() < deadline {
            let label = headline.exists ? headline.label : "(missing)"
            let kind = Self.kind(of: label)
            if label != lastLabel {
                lastLabel = label
                print("DROPPY-UITEST headline: \(label)")
            }
            if kind != lastKind {
                lastKind = kind
                timeline.append(label)
                snap("drive-\(timeline.count)-\(kind)")
            }
            // Foreground notifications show as banners over the app.
            let banner = springboard.otherElements["NotificationShortLookView"].firstMatch
            if banner.exists, banners.last != banner.label {
                banners.append(banner.label)
                print("DROPPY-UITEST banner: \(banner.label)")
                snap("drive-banner-\(banners.count)")
            }
            if kind == "offline" {
                sawOffline = true
                if !checkedLockScreen {
                    checkedLockScreen = true
                    sleep(2)
                    XCUIDevice.shared.press(.home)
                    sleep(4)
                    snap("drive-home-screen-live-activity")
                    captureLockScreen("drive-lock-screen-live-activity")
                    app.activate()
                    _ = headline.waitForExistence(timeout: 5)
                }
            }
            if sawOffline && kind == "clear" { break }
            sleep(1)
        }

        print("DROPPY-UITEST timeline: \(timeline.joined(separator: " | "))")
        print("DROPPY-UITEST banners: \(banners.joined(separator: " | "))")
        XCTAssertTrue(timeline.contains { Self.kind(of: $0) == "approaching" }, "Never warned about the dead zone: \(timeline)")
        XCTAssertTrue(sawOffline, "Never lost signal in the simulated dead zone: \(timeline)")
        XCTAssertEqual(lastKind, "clear", "Did not recover after the dead zone: \(timeline)")

        let stop = app.buttons["drive.stop"]
        if stop.exists {
            stop.tap()
            XCTAssertTrue(app.buttons["idle.start"].waitForExistence(timeout: 5), "Ending the demo did not return to idle")
            snap("drive-ended")
        }
    }

    /// Real destination search and routing through MapKit (needs network on the runner).
    func testDestinationSearchAndRoute() throws {
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 39.7392, longitude: -104.9903))
        let app = XCUIApplication()
        app.launchArguments = ["-resetData", "-skipOnboarding"]
        app.launch()

        let search = app.buttons["idle.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        search.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Search field did not appear")
        field.tap()
        field.typeText("Telluride, CO")

        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Telluride'")).firstMatch
        guard result.waitForExistence(timeout: 20) else {
            snap("search-no-results")
            throw XCTSkip("MapKit search returned nothing; the runner may be offline")
        }
        snap("search-results")
        result.tap()
        acceptSystemAlerts(timeout: 6)

        let headline = element(app, "status.headline")
        XCTAssertTrue(headline.waitForExistence(timeout: 20), "Choosing a destination did not start a drive")
        snap("real-route-0-started")
        acceptSystemAlerts(timeout: 2)
        let planned = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' to go'")).firstMatch
        XCTAssertTrue(planned.waitForExistence(timeout: 45), "No route was planned to the chosen destination")
        sleep(4)
        print("DROPPY-UITEST real route status: \(headline.label) / \(planned.exists ? planned.label : "-")")
        snap("real-route-1")
        sleep(6)
        snap("real-route-2")

        let stop = app.buttons["drive.stop"]
        XCTAssertTrue(stop.exists)
        stop.tap()
        let confirm = app.buttons["End drive"].firstMatch
        if confirm.waitForExistence(timeout: 3) {
            snap("real-route-confirm-end")
            confirm.tap()
        }
        XCTAssertTrue(app.buttons["idle.start"].waitForExistence(timeout: 5), "Ending the drive did not return to idle")
        app.tabBars.buttons["Trips"].tap()
        snap("real-route-trips")
        let trip = app.cells.firstMatch
        if trip.waitForExistence(timeout: 3) {
            trip.tap()
            sleep(2)
            snap("real-route-trip-detail")
        }
    }

    // MARK: - Helpers

    private static func kind(of headline: String) -> String {
        if headline.hasPrefix("Dead zone in") { return "approaching" }
        if headline.hasPrefix("Signal may drop") { return "imminent" }
        if headline.hasPrefix("No signal") { return "offline" }
        if headline.hasPrefix("No dead zones") { return "clear" }
        if headline.hasPrefix("Logging") { return "noroute" }
        return "other"
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Taps through permission prompts (location, notifications) until none is left.
    private func acceptSystemAlerts(timeout: TimeInterval = 4) {
        var wait = timeout
        for _ in 0..<4 {
            let alert = springboard.alerts.firstMatch
            guard alert.waitForExistence(timeout: wait) else { return }
            print("DROPPY-UITEST system alert: \(alert.label)")
            let preferred = ["Allow While Using App", "Change to Always Allow", "Allow", "Allow Once", "OK"]
            if let label = preferred.first(where: { alert.buttons[$0].exists }) {
                alert.buttons[label].tap()
            } else if alert.buttons.count > 0 {
                alert.buttons.element(boundBy: alert.buttons.count - 1).tap()
            }
            wait = 1.5
        }
    }

    /// Locks the simulator to photograph the Lock Screen Live Activity, then unlocks.
    /// Uses XCUIDevice's lock button, which isn't public API; skipped if unavailable.
    private func captureLockScreen(_ name: String) {
        let device = XCUIDevice.shared
        let lock = NSSelectorFromString("pressLockButton")
        guard device.responds(to: lock) else { return }
        device.perform(lock)
        sleep(2)
        device.press(.home) // wakes the screen without unlocking
        sleep(2)
        snap(name)
        springboard.swipeUp() // no passcode in the simulator
        sleep(1)
    }

    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
