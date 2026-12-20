import CoreLocation
import DroppyCore
import Foundation

struct LocationFix: Equatable {
    var coordinate: Coordinate
    var horizontalAccuracy: Double
    /// m/s, or nil when unknown.
    var speed: Double?
    /// Degrees, or nil when unknown.
    var course: Double?
    var timestamp: Date
}

/// Where positions come from: GPS for real drives, a script for demo drives.
@MainActor
protocol LocationSource: AnyObject {
    var onFix: ((LocationFix) -> Void)? { get set }
    func start()
    func stop()
}

/// Wraps CLLocationManager for continuous, background-capable navigation-grade
/// updates during a drive.
@MainActor
final class LocationService: NSObject, LocationSource, CLLocationManagerDelegate {
    var onFix: ((LocationFix) -> Void)?
    var onAuthorizationChange: ((CLAuthorizationStatus) -> Void)?

    private let manager = CLLocationManager()
    private(set) var lastKnown: CLLocation?
    /// A drive asked for updates; begin as soon as permission is granted.
    private var wantsUpdates = false

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .automotiveNavigation
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
    }

    var authorization: CLAuthorizationStatus { manager.authorizationStatus }

    var isAuthorized: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    func requestWhenInUse() { manager.requestWhenInUseAuthorization() }
    func requestAlways() { manager.requestAlwaysAuthorization() }

    /// One-off position for things like searching nearby destinations.
    func refreshLastKnown() {
        if isAuthorized { manager.requestLocation() }
    }

    func start() {
        wantsUpdates = true
        guard isAuthorized else {
            requestWhenInUse()
            return
        }
        beginUpdates()
    }

    private func beginUpdates() {
        // Requires the "location" background mode. With When-In-Use permission,
        // updates continue in the background because the drive started in the
        // foreground; iOS shows the blue location pill.
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
    }

    func stop() {
        wantsUpdates = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let fixes = locations.map(Self.fix(from:))
        let latest = locations.last
        Task { @MainActor in
            if let latest { self.lastKnown = latest }
            for fix in fixes { self.onFix?(fix) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // kCLErrorLocationUnknown is transient (tunnels, urban canyons); keep going.
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            if self.wantsUpdates && self.isAuthorized { self.beginUpdates() }
            self.onAuthorizationChange?(status)
        }
    }

    nonisolated static func fix(from l: CLLocation) -> LocationFix {
        LocationFix(
            coordinate: Coordinate(latitude: l.coordinate.latitude, longitude: l.coordinate.longitude),
            horizontalAccuracy: l.horizontalAccuracy,
            speed: l.speed >= 0 ? l.speed : nil,
            course: l.course >= 0 ? l.course : nil,
            timestamp: l.timestamp
        )
    }
}

/// Plays a scripted drive (demo mode and UI tests). `timeScale` > 1 fast-forwards.
@MainActor
final class SimulatedLocationSource: LocationSource {
    var onFix: ((LocationFix) -> Void)?
    let drive: SimulatedDrive
    let timeScale: Double
    private(set) var elapsed: TimeInterval = 0
    private var timer: Timer?

    init(drive: SimulatedDrive, timeScale: Double) {
        self.drive = drive
        self.timeScale = max(0.1, timeScale)
    }

    var current: SimulatedDrive.Fix { drive.fix(at: elapsed) }

    func start() {
        stop()
        emit()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.elapsed += self.timeScale
                self.emit()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func emit() {
        let f = drive.fix(at: elapsed)
        onFix?(LocationFix(coordinate: f.coordinate, horizontalAccuracy: 5, speed: f.speed,
                           course: f.course, timestamp: SimulatedClock.date(elapsed: elapsed)))
        if f.finished { stop() }
    }
}

/// Simulated time: starts at launch and runs `timeScale` times faster, so ETAs,
/// countdowns and alert timing behave consistently in fast-forwarded demos.
enum SimulatedClock {
    static let origin = Date()
    static func date(elapsed: TimeInterval) -> Date { origin.addingTimeInterval(elapsed) }
}
