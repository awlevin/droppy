import DroppyCore
import DroppyStore
import Foundation
import Observation

/// Owns the app's long-lived objects. One instance, shared with App Intents.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let settings: AppSettings
    let store: DroppyStore
    let index: CoverageIndex
    let tiles: TileService
    let uploader: Uploader
    let alerts = AlertService()
    let liveActivity = LiveActivityService()
    let routes = RouteService()
    let gps = LocationService()
    let session: DriveSession
    private(set) var storageProblem: String?
    private(set) var totals: DroppyStore.Totals?

    /// Launch arguments used by UI tests and demos.
    let launch = LaunchOptions(ProcessInfo.processInfo.arguments)

    private init() {
        if launch.resetData {
            UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? "")
            try? FileManager.default.removeItem(at: Self.databaseURL)
        }
        let settings = AppSettings()
        if launch.skipOnboarding { settings.onboardingComplete = true }
        self.settings = settings

        var problem: String?
        let store: DroppyStore
        do {
            store = try DroppyStore(path: Self.databaseURL.path)
        } catch {
            problem = "Couldn't open local storage (\(error)). Drives won't be saved this session."
            store = (try? DroppyStore.inMemory()) ?? { fatalError("SQLite unavailable") }()
        }
        self.store = store
        storageProblem = problem

        let index = CoverageIndex(carrier: settings.carrier)
        self.index = index
        tiles = TileService(store: store, index: index, settings: settings)
        uploader = Uploader(store: store, settings: settings)
        session = DriveSession(settings: settings, store: store, index: index, tiles: tiles, uploader: uploader,
                               alerts: alerts, liveActivity: liveActivity, routes: routes, gps: gps)
    }

    static var databaseURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("droppy.sqlite")
    }

    /// Called once at launch.
    func onLaunch() async {
        await alerts.refreshAuthorization()
        if !session.isActive { liveActivity.endAll() }
        await closeUnfinishedTrips()
        try? await store.pruneTileCache(olderThan: Date().addingTimeInterval(-14 * 86_400))
        await refreshTotals()
        gps.refreshLastKnown()
        if launch.simulateDrive {
            if launch.requestNotifications { await alerts.requestAuthorization() }
            session.startDemo(timeScale: launch.simTimeScale)
        }
        // Anything recorded while offline last time.
        await uploader.run(activeTrip: nil, position: nil)
    }

    /// Trips cut short when the app was killed: close them at their last point.
    private func closeUnfinishedTrips() async {
        guard let open = try? await store.unfinishedTrips() else { return }
        for trip in open where trip.id != session.tripId {
            let end = (try? await store.tripPoints(tripId: trip.id))?.last
            try? await store.endTrip(id: trip.id, at: Date(), end: end ?? trip.start, stats: trip.stats)
        }
    }

    func refreshTotals() async {
        totals = try? await store.totals()
    }

    func startDrive(planned: PlannedRoute? = nil, destination: SavedDestination? = nil) async {
        if !gps.isAuthorized { gps.requestWhenInUse() }
        if !alerts.notificationsAllowed { await alerts.requestAuthorization() }
        await session.start(planned: planned, destination: destination)
    }

    func stopDrive() async {
        await session.stop()
        await refreshTotals()
    }

    func carrierChanged() {
        guard !session.isActive else { return }
        index.reset(carrier: settings.carrier)
        tiles.reset()
    }

    func deleteAllData() async {
        guard !session.isActive else { return }
        try? await store.deleteEverything()
        index.reset(carrier: settings.carrier)
        tiles.reset()
        settings.recentDestinations = []
        await refreshTotals()
    }
}

struct LaunchOptions {
    var resetData = false
    var skipOnboarding = false
    var simulateDrive = false
    var requestNotifications = false
    var simTimeScale: Double = 1

    init(_ args: [String]) {
        resetData = args.contains("-resetData")
        skipOnboarding = args.contains("-skipOnboarding")
        simulateDrive = args.contains("-simulateDrive")
        requestNotifications = args.contains("-requestNotifications")
        if let i = args.firstIndex(of: "-simTimeScale"), i + 1 < args.count, let v = Double(args[i + 1]) {
            simTimeScale = v
        }
    }
}
