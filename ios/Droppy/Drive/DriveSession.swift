import DroppyCore
import DroppyStore
import Foundation
import MapKit
import Observation

enum RouteSource: Equatable {
    case none
    /// Turn-by-turn directions to a destination the user picked.
    case directions(String)
    /// A past drive this one is following.
    case learned(String?)
    /// The scripted demo drive.
    case demo(String)

    var label: String? {
        switch self {
        case .none: return nil
        case .directions(let name): return name
        case .learned(let name): return name.map { "\($0) (usual route)" } ?? "Your usual route"
        case .demo(let name): return name
        }
    }
}

struct DriveStatus: Equatable {
    enum Kind: Equatable { case noRoute, clear, approaching, inZone, offline }
    var kind: Kind
    var headline: String
    var detail: String
    var countdownTo: Date?
    var countUpFrom: Date?
}

/// Runs a drive: follows GPS, checks connectivity on an adaptive schedule,
/// predicts dead zones along the route, and warns ahead of them.
@MainActor
@Observable
final class DriveSession {
    // MARK: State the UI reads
    private(set) var isActive = false
    private(set) var isDemo = false
    private(set) var tripId: UUID?
    private(set) var startedAt: Date?
    private(set) var lastFix: LocationFix?
    private(set) var speed: Double = 0
    private(set) var breadcrumbs: [Coordinate] = []
    private(set) var route: RoutePath?
    private(set) var routeSource: RouteSource = .none
    private(set) var routeETA: TimeInterval?
    private(set) var progress: Double = 0
    private(set) var profile: CoverageProfile = .empty
    private(set) var isOnline = true
    private(set) var offlineSince: Date?
    private(set) var lastRTT: Int?
    private(set) var radio: String?
    private(set) var cellularDenied = false
    private(set) var stats = TripStats()
    private(set) var lastAlert: Phrasing.AlertText?
    private(set) var lastAlertAt: Date?
    private(set) var isRouting = false
    private(set) var routeError: String?
    /// A destination we still need directions to (no fix or no signal yet). Retried
    /// as fixes arrive and when signal returns.
    private(set) var pendingDestination: SavedDestination?
    /// End (route meters) of the predicted dead zone we're in or just left. Predictions
    /// are approximate, so signal returning a little late is still "that zone".
    private var recentZoneEnd: Double?
    private var lastRouteAttempt: Date?
    /// Bumped when coverage data changes, so maps can redraw.
    private(set) var coverageVersion = 0

    // MARK: Dependencies
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let store: DroppyStore
    @ObservationIgnored private let realIndex: CoverageIndex
    @ObservationIgnored private let tiles: TileService
    @ObservationIgnored private let uploader: Uploader
    @ObservationIgnored private let alerts: AlertService
    @ObservationIgnored private let liveActivity: LiveActivityService
    @ObservationIgnored private let routes: RouteService
    @ObservationIgnored private let gps: LocationService

    // MARK: Internals
    @ObservationIgnored private(set) var index: CoverageIndex
    @ObservationIgnored private var location: LocationSource
    @ObservationIgnored private var connectivity: ConnectivityProvider
    @ObservationIgnored private var simulation: SimulatedLocationSource?
    @ObservationIgnored private var timeScale: Double = 1
    @ObservationIgnored private var planner = AlertPlanner()
    @ObservationIgnored private var speedEstimator = SpeedEstimator()
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var housekeepingTask: Task<Void, Never>?
    @ObservationIgnored private var probeInFlight = false
    @ObservationIgnored private var pathProbePending = false
    @ObservationIgnored private var lastFailureAt: Date?
    @ObservationIgnored private var lastProfileBuild: (time: Date, position: Double)?
    @ObservationIgnored private var lastPrefetch: (time: Date, position: Double)?
    @ObservationIgnored private var needsTripStart = false
    @ObservationIgnored private var crumbSeq = 0
    @ObservationIgnored private var offRouteSince: Date?
    @ObservationIgnored private var lastReroute: Date?
    @ObservationIgnored private var lastMatchAttempt: Date?
    @ObservationIgnored private var learnedTrips: [LearnedTrip] = []
    @ObservationIgnored private var destination: SavedDestination?

    init(settings: AppSettings, store: DroppyStore, index: CoverageIndex, tiles: TileService, uploader: Uploader,
         alerts: AlertService, liveActivity: LiveActivityService, routes: RouteService, gps: LocationService) {
        self.settings = settings
        self.store = store
        self.realIndex = index
        self.index = index
        self.tiles = tiles
        self.uploader = uploader
        self.alerts = alerts
        self.liveActivity = liveActivity
        self.routes = routes
        self.gps = gps
        self.location = gps
        self.connectivity = CellularConnectivity(host: Self.probeHost(settings.serverURL))
        tiles.onChange = { [weak self] in self?.coverageChanged() }
    }

    static func probeHost(_ server: URL?) -> String { server?.host ?? "www.apple.com" }

    /// Simulated time in demo drives (fast-forwardable), wall time otherwise.
    private func now() -> Date {
        if let simulation { return SimulatedClock.date(elapsed: simulation.elapsed) }
        return Date()
    }

    /// Converts "this many simulated seconds from now" into a wall-clock date,
    /// so countdowns tick correctly even when a demo is fast-forwarded.
    private func wallDate(in seconds: TimeInterval) -> Date {
        Date().addingTimeInterval(seconds / timeScale)
    }

    private var persist: Bool { !isDemo }

    // MARK: - Lifecycle

    func start(planned: PlannedRoute? = nil, destination: SavedDestination? = nil) async {
        guard !isActive else { return }
        resetState()
        isDemo = false
        timeScale = 1
        simulation = nil
        index = realIndex
        location = gps
        connectivity = CellularConnectivity(host: Self.probeHost(settings.serverURL))
        tiles.offline = false

        let id = UUID()
        tripId = id
        startedAt = Date()
        let startPoint = gps.lastKnown.map { LocationService.fix(from: $0).coordinate }
        needsTripStart = startPoint == nil
        try? await store.startTrip(TripRecord(id: id, carrier: settings.carrier, startedAt: Date(),
                                              destination: planned?.destinationName ?? destination?.name,
                                              start: startPoint ?? Coordinate(latitude: 0, longitude: 0)))
        learnedTrips = (try? await store.learnedTrips()) ?? []
        if let planned {
            apply(planned, destination: destination)
        } else if let destination {
            pendingDestination = destination
        }
        begin()
        if planned == nil, let destination { Task { await navigate(to: destination) } }
    }

    /// The scripted Denver -> Telluride demo. Nothing it records is saved or shared.
    func startDemo(timeScale scale: Double = 1) {
        guard !isActive else { return }
        resetState()
        isDemo = true
        timeScale = max(1, scale)
        let drive = SimulatedDrive.denverToTelluride()
        let sim = SimulatedLocationSource(drive: drive, timeScale: timeScale)
        simulation = sim
        location = sim
        connectivity = SimulatedConnectivity(source: sim)
        let demoIndex = CoverageIndex(carrier: settings.carrier, now: { [weak sim] in
            SimulatedClock.date(elapsed: sim?.elapsed ?? 0)
        })
        drive.syntheticTiles(carrier: settings.carrier).forEach(demoIndex.insert)
        index = demoIndex
        tiles.offline = true
        tripId = UUID()
        startedAt = Date()
        route = drive.route
        routeSource = .demo("Telluride (demo)")
        routeETA = drive.route.length / drive.speed
        progress = drive.startDistance
        begin()
    }

    private func begin() {
        isActive = true
        planner = AlertPlanner(settings: settings.alertSettings)
        location.onFix = { [weak self] fix in self?.handleFix(fix) }
        connectivity.onPathChange = { [weak self] path in self?.handlePath(path) }
        location.start()
        connectivity.start()
        radio = connectivity.radio
        rebuildProfile(force: true)
        prefetch(force: true)
        liveActivity.start(destination: routeSource.label, state: activityState())
        startProbeLoop()
        startHousekeeping()
    }

    func stop() async {
        guard isActive else { return }
        isActive = false
        probeTask?.cancel()
        housekeepingTask?.cancel()
        location.stop()
        connectivity.stop()
        location.onFix = nil
        connectivity.onPathChange = nil
        if !isOnline, let since = offlineSince {
            let d = now().timeIntervalSince(since)
            stats.offlineSeconds += d
            stats.longestOutage = max(stats.longestOutage, d)
        }
        liveActivity.end(final: nil)
        if persist, let tripId {
            try? await store.endTrip(id: tripId, at: Date(), end: lastFix?.coordinate, stats: stats)
            await uploader.run(activeTrip: nil, position: nil)
        }
        if isDemo { index = realIndex }
        simulation = nil
        tiles.offline = false
    }

    private func resetState() {
        tripId = nil
        startedAt = nil
        lastFix = nil
        speed = 0
        breadcrumbs = []
        route = nil
        routeSource = .none
        routeETA = nil
        progress = 0
        profile = .empty
        isOnline = true
        offlineSince = nil
        lastRTT = nil
        cellularDenied = false
        stats = TripStats()
        lastAlert = nil
        lastAlertAt = nil
        routeError = nil
        pendingDestination = nil
        lastRouteAttempt = nil
        recentZoneEnd = nil
        speedEstimator.reset()
        lastFailureAt = nil
        lastProfileBuild = nil
        lastPrefetch = nil
        crumbSeq = 0
        offRouteSince = nil
        lastReroute = nil
        lastMatchAttempt = nil
        destination = nil
        probeInFlight = false
        pathProbePending = false
    }

    // MARK: - Routes

    /// Uses a planned route for predictions (at start, or mid-drive).
    func apply(_ planned: PlannedRoute, destination: SavedDestination? = nil) {
        route = planned.path
        routeSource = .directions(planned.destinationName)
        routeETA = planned.expectedTravelTime
        self.destination = destination ?? SavedDestination(name: planned.destinationName,
                                                            latitude: planned.destination.latitude,
                                                            longitude: planned.destination.longitude)
        routeError = nil
        pendingDestination = nil
        offRouteSince = nil
        progress = lastFix.flatMap { planned.path.project($0.coordinate)?.distanceAlong } ?? 0
        if let d = self.destination { settings.remember(d) }
        if persist, let tripId {
            let stats = self.stats
            Task { try? await store.updateTrip(id: tripId, destination: planned.destinationName, stats: stats) }
        }
        rebuildProfile(force: true)
        prefetch(force: true)
        updateLiveActivity()
    }

    /// Plans a route to `saved` and applies it. On failure (no position or no signal
    /// yet) the destination stays pending and is retried.
    func navigate(to saved: SavedDestination) async {
        guard isActive, !isDemo else { return }
        pendingDestination = saved
        lastRouteAttempt = Date()
        isRouting = true
        defer { isRouting = false }
        let origin = lastFix?.coordinate ?? gps.lastKnown.map { LocationService.fix(from: $0).coordinate }
        do {
            let planned = try await routes.route(to: saved, from: origin)
            guard isActive, pendingDestination == saved else { return } // stopped, or picked another place
            apply(planned, destination: saved)
        } catch {
            guard isActive, pendingDestination == saved else { return }
            routeError = isOnline ? "Couldn't get directions yet. Trying again shortly." : "Waiting for signal to plan the route."
        }
    }

    func navigate(to item: MKMapItem) async {
        let c = item.placemark.coordinate
        await navigate(to: SavedDestination(name: item.name ?? "Destination", latitude: c.latitude, longitude: c.longitude))
    }

    private func retryPendingRoute(force: Bool = false) {
        guard let pending = pendingDestination, !isRouting, isOnline || force else { return }
        if !force, let last = lastRouteAttempt, Date().timeIntervalSince(last) < 15 { return }
        Task { await navigate(to: pending) }
    }

    func clearRoute() {
        guard !isDemo else { return }
        pendingDestination = nil
        route = nil
        routeSource = .none
        routeETA = nil
        destination = nil
        profile = .empty
        lastMatchAttempt = nil
        updateLiveActivity()
    }

    // MARK: - Location

    private func handleFix(_ fix: LocationFix) {
        guard isActive, fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= 100 else { return }
        var derivedSpeed: Double?
        if let prev = lastFix {
            let d = Geo.distance(prev.coordinate, fix.coordinate)
            let dt = fix.timestamp.timeIntervalSince(prev.timestamp)
            if dt > 0 {
                derivedSpeed = d / dt
                if d / dt < 70 { stats.distance += d } // ignore GPS jumps
            }
        }
        let isFirstFix = lastFix == nil
        lastFix = fix
        if let s = fix.speed ?? derivedSpeed { speedEstimator.add(speed: s, at: fix.timestamp) }
        speed = speedEstimator.value

        if persist, needsTripStart, let tripId {
            needsTripStart = false
            let c = fix.coordinate
            Task { try? await store.updateTripStart(id: tripId, start: c) }
        }
        recordBreadcrumb(fix)
        updateRouteProgress(fix)
        retryPendingRoute(force: isFirstFix)
        // The loop's opening probe usually runs before GPS has a fix; take one now.
        if isFirstFix { Task { await takeProbe(trigger: .scheduled) } }
        if route == nil { tryLearnedRoute(fix) }
        rebuildProfile(force: false)
        evaluateAlerts()
        prefetch(force: false)
        updateLiveActivity()
    }

    private func recordBreadcrumb(_ fix: LocationFix) {
        if let last = breadcrumbs.last, Geo.distance(last, fix.coordinate) < 50 { return }
        breadcrumbs.append(fix.coordinate)
        guard persist, let tripId else { return }
        let seq = crumbSeq
        crumbSeq += 1
        Task { try? await store.appendTripPoint(tripId: tripId, seq: seq, coordinate: fix.coordinate, at: fix.timestamp) }
    }

    private func updateRouteProgress(_ fix: LocationFix) {
        guard let route else { return }
        if isDemo, let sim = simulation {
            progress = sim.current.distance
            return
        }
        var proj = route.project(fix.coordinate, window: max(0, progress - 300)...(progress + 3_000))
        if (proj?.crossTrack ?? .infinity) > 120, let global = route.project(fix.coordinate),
           global.crossTrack < (proj?.crossTrack ?? .infinity) {
            proj = global
        }
        guard let p = proj else { return }
        if p.crossTrack <= 120 {
            progress = p.distanceAlong
            offRouteSince = nil
            return
        }
        let t = now()
        if offRouteSince == nil { offRouteSince = t }
        guard let since = offRouteSince, t.timeIntervalSince(since) > 20 else { return }
        handleOffRoute(since: since)
    }

    private func handleOffRoute(since: Date) {
        switch routeSource {
        case .learned:
            // This isn't the usual route today; look for another match.
            clearRoute()
        case .directions:
            let t = now()
            if let destination, isOnline, (lastReroute.map { t.timeIntervalSince($0) > 60 } ?? true) {
                lastReroute = t
                Task { await navigate(to: destination) }
            } else if t.timeIntervalSince(since) > 120 {
                // Can't reroute (no signal): stop predicting from a route we're not on,
                // and re-plan once signal is back.
                let target = destination
                clearRoute()
                pendingDestination = target
                routeError = "You left the planned route. Warnings resume when it can be re-planned."
            }
        case .none, .demo:
            break
        }
    }

    private func tryLearnedRoute(_ fix: LocationFix) {
        guard !isDemo, !learnedTrips.isEmpty else { return }
        let t = now()
        if let last = lastMatchAttempt, t.timeIntervalSince(last) < 10 { return }
        lastMatchAttempt = t
        let recent = Array(breadcrumbs.suffix(20))
        let course = speed > 3 ? fix.course : nil
        guard let match = RouteMatcher().match(position: fix.coordinate, course: course, recent: recent,
                                               trips: learnedTrips) else { return }
        route = match.trip.path
        routeSource = .learned(match.trip.destinationName)
        progress = match.progress
        routeETA = nil
        rebuildProfile(force: true)
        prefetch(force: true)
    }

    // MARK: - Coverage

    private func coverageChanged() {
        coverageVersion &+= 1
        rebuildProfile(force: true)
        evaluateAlerts()
        updateLiveActivity()
    }

    private func rebuildProfile(force: Bool) {
        guard let route else {
            if profile != .empty { profile = .empty }
            return
        }
        let t = now()
        if !force, let last = lastProfileBuild, t.timeIntervalSince(last.time) < 5, abs(progress - last.position) < 150 {
            return
        }
        lastProfileBuild = (t, progress)
        let horizon = min(90_000, max(25_000, speed * 50 * 60))
        let idx = index
        profile = CoverageProfile.build(route: route, from: progress, horizon: horizon) { idx.estimate(cell: $0) }
        if let zone = profile.deadZones.first(where: { $0.start <= progress + 300 && $0.end > progress }) {
            recentZoneEnd = zone.end
        }
    }

    private func prefetch(force: Bool) {
        guard !isDemo else { return }
        let t = now()
        if !force, let last = lastPrefetch, t.timeIntervalSince(last.time) < 30, abs(progress - last.position) < 2_000 {
            return
        }
        lastPrefetch = (t, progress)
        var ids: [String] = []
        if let route {
            // The whole rest of the route on start, while there's still signal.
            let points = route.samples(from: progress, to: route.length, spacing: 1_000).map(\.coordinate)
            ids = Geohash.tiles(covering: points, buffer: 400)
        } else if let fix = lastFix {
            ids = Geohash.tiles(covering: [fix.coordinate], buffer: 4_000)
        }
        guard !ids.isEmpty else { return }
        let allowNetwork = isOnline
        Task { await tiles.ensure(Array(ids.prefix(400)), allowNetwork: allowNetwork) }
    }

    // MARK: - Alerts

    private func evaluateAlerts() {
        guard isActive else { return }
        planner.settings = settings.alertSettings
        for alert in planner.evaluate(profile: profile, position: progress, speed: speed) {
            deliver(alert)
        }
    }

    private func deliver(_ alert: DriveAlert) {
        alerts.deliver(alert, units: settings.units, speak: settings.speakAlerts)
        lastAlert = Phrasing.text(for: alert, units: settings.units)
        lastAlertAt = Date()
    }

    // MARK: - Connectivity

    private func handlePath(_ path: CellularPath) {
        cellularDenied = path.isDenied
        guard isActive, !path.isDenied else { return }
        if !path.isAvailable { setOnline(false, at: now()) }
        Task { await takeProbe(trigger: .path) }
    }

    private func startProbeLoop() {
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            // A first reading right away.
            await self?.takeProbe(trigger: .scheduled)
            while !Task.isCancelled {
                guard let self else { return }
                let plan = ProbeScheduler.next(for: self.probeContext(), config: ProbeSchedulerConfig())
                let wallSeconds = plan.interval / self.timeScale
                try? await Task.sleep(nanoseconds: UInt64(max(0.2, wallSeconds) * 1_000_000_000))
                if Task.isCancelled { return }
                await self.takeProbe(trigger: plan.trigger)
            }
        }
    }

    private func probeContext() -> ProbeContext {
        ProbeContext(
            isOnline: isOnline,
            speed: speed,
            secondsSinceLastFailure: lastFailureAt.map { now().timeIntervalSince($0) },
            distanceToNextEdge: profile.distanceToNextEdge(from: progress),
            distanceToUnknown: profile.distanceToUnknown(from: progress)
        )
    }

    private func takeProbe(trigger: ProbeTrigger) async {
        guard isActive, let fix = lastFix, let tripId else { return }
        if probeInFlight {
            if trigger == .path { pathProbePending = true }
            return
        }
        let t = now()
        // No recent GPS (tunnel, garage): we can't say where this reading was.
        guard t.timeIntervalSince(fix.timestamp) < 15 else { return }
        let path = connectivity.path
        cellularDenied = path.isDenied
        guard !path.isDenied else { return }

        probeInFlight = true
        let result = path.isAvailable ? await connectivity.probe() : ProbeResult(outcome: .nopath, rttMs: nil)
        probeInFlight = false
        guard isActive, self.tripId == tripId else { return }

        let sample = ProbeSample(tripId: tripId, carrier: settings.carrier, timestamp: t, coordinate: fix.coordinate,
                                 horizontalAccuracy: fix.horizontalAccuracy, speed: fix.speed, course: fix.course,
                                 outcome: result.outcome, rttMs: result.rttMs, radio: connectivity.radio, trigger: trigger)
        stats.samples += 1
        index.record(sample)
        if result.outcome.isConnected {
            lastRTT = result.rttMs
            radio = connectivity.radio
        } else {
            lastFailureAt = t
        }
        setOnline(result.outcome.isConnected, at: t)
        if persist {
            let share = settings.shareData
            Task {
                _ = try? await store.insert(sample)
                if !share { try? await store.mark([sample.id], as: .localOnly) }
            }
        }
        coverageVersion &+= 1
        rebuildProfile(force: false)

        if pathProbePending {
            pathProbePending = false
            await takeProbe(trigger: .path)
        }
    }

    private func setOnline(_ online: Bool, at t: Date) {
        guard online != isOnline else { return }
        isOnline = online
        if !online {
            offlineSince = t
            stats.drops += 1
        } else if let since = offlineSince {
            let d = t.timeIntervalSince(since)
            stats.offlineSeconds += d
            stats.longestOutage = max(stats.longestOutage, d)
            offlineSince = nil
        }
        if let alert = planner.connectivityChanged(isOnline: online, at: t) { deliver(alert) }
        if online { retryPendingRoute() }
        updateLiveActivity()
    }

    // MARK: - Housekeeping

    private func startHousekeeping() {
        housekeepingTask?.cancel()
        housekeepingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self else { return }
                guard self.isActive, self.persist, let tripId = self.tripId else { continue }
                let stats = self.stats
                let destinationName = self.routeSource.label
                try? await self.store.updateTrip(id: tripId, destination: destinationName, stats: stats)
                if self.isOnline {
                    await self.uploader.run(activeTrip: tripId, position: self.lastFix?.coordinate)
                }
            }
        }
    }

    // MARK: - Presentation

    /// Meters of road the coverage strip shows: about 45 minutes of driving.
    var stripSpan: Double { min(max(15_000, speed * 45 * 60), 80_000) }

    var stripMinutes: Int { Int((stripSpan / max(speed, 5) / 60).rounded()) }

    var strip: [StripSegment] {
        route == nil ? [] : profile.strip(from: progress, span: stripSpan, maxSegments: 32)
    }

    var status: DriveStatus {
        let units = settings.units
        let v = max(speed, 5)
        if !isOnline {
            if let zone = profile.deadZones.first(where: { $0.start <= progress + 300 && $0.end > progress }) {
                let secs = (zone.end - progress) / v
                return DriveStatus(kind: .inZone, headline: "No signal",
                                   detail: "Back in about \(Phrasing.duration(secs)) · \(Phrasing.distance(zone.end - progress, units: units))",
                                   countdownTo: wallDate(in: secs))
            }
            let since = offlineSince.map { Date().addingTimeInterval(-now().timeIntervalSince($0) / timeScale) }
            if let end = recentZoneEnd, progress >= end, progress - end < 2_000 {
                return DriveStatus(kind: .inZone, headline: "No signal",
                                   detail: "Should be back any moment", countUpFrom: since)
            }
            return DriveStatus(kind: .offline, headline: "No signal",
                               detail: route == nil ? "Mapping this dead zone as you drive" : "Not on the map yet. Mapping it now.",
                               countUpFrom: since)
        }
        guard route != nil else {
            return DriveStatus(kind: .noRoute, headline: "Logging coverage",
                               detail: "Set a destination to get warnings before you lose signal")
        }
        if let zone = profile.zone(containing: progress) {
            let secs = (zone.end - progress) / v
            return DriveStatus(kind: .approaching, headline: "Signal may drop any moment",
                               detail: "Weak area for about \(Phrasing.duration(secs)) more",
                               countdownTo: wallDate(in: secs))
        }
        if let next = profile.nextZone(after: progress) {
            let meters = next.start - progress
            let secs = meters / v
            let dur = next.length / v
            let headline = speed >= 3 ? "Dead zone in \(Phrasing.duration(secs))" : "Dead zone in \(Phrasing.distance(meters, units: units))"
            return DriveStatus(kind: .approaching, headline: headline,
                               detail: "No signal for about \(Phrasing.duration(dur)) · starts \(Phrasing.distance(meters, units: units)) ahead",
                               countdownTo: speed >= 3 ? wallDate(in: secs) : nil)
        }
        // "Clear" only covers road we have data for; never present unknown as clear.
        let unknownAhead = profile.distanceToUnknown(from: progress)
        if let u = unknownAhead, u < 300 {
            return DriveStatus(kind: .noRoute, headline: "Mapping this road",
                               detail: "No coverage data here yet. This drive adds it, so next time you'll get warnings.")
        }
        let clear = max(0, min(profile.end, progress + (unknownAhead ?? .infinity)) - progress)
        let atEnd = unknownAhead == nil && (route.map { profile.end >= $0.length - 1 } ?? false)
        let detail = speed >= 3
            ? "Clear for the next \(Phrasing.duration(clear / v))\(atEnd ? ", to your destination" : "")"
            : "Clear for the next \(Phrasing.distance(clear, units: units))"
        return DriveStatus(kind: .clear, headline: "No dead zones ahead", detail: detail)
    }

    func activityState() -> DriveActivityAttributes.ContentState {
        let s = status
        let mode: DriveActivityAttributes.ContentState.Mode
        switch s.kind {
        case .noRoute: mode = .noRoute
        case .clear: mode = .clear
        case .approaching: mode = .approaching
        case .inZone: mode = .inZone
        case .offline: mode = .offline
        }
        return DriveActivityAttributes.ContentState(
            mode: mode, headline: s.headline, detail: s.detail, countdownTo: s.countdownTo,
            countUpFrom: s.countUpFrom, strip: strip, stripMinutes: stripMinutes,
            isOnline: isOnline, radio: radio
        )
    }

    private func updateLiveActivity() {
        guard isActive else { return }
        liveActivity.update(activityState())
    }
}
