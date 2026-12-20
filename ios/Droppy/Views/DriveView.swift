import DroppyCore
import MapKit
import SwiftUI

struct DriveView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            Group {
                if model.session.isActive {
                    ActiveDriveView()
                } else {
                    IdleView()
                }
            }
            .background(Color(red: 0.04, green: 0.07, blue: 0.12).ignoresSafeArea())
        }
    }
}

// MARK: - Idle

private struct IdleView: View {
    @Environment(AppModel.self) private var model
    @State private var showSearch = false
    @State private var planning: String?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Droppy")
                    .font(.largeTitle.bold())
                    .padding(.top, 8)
                Text("Warnings before you lose signal, and for how long.")
                    .foregroundStyle(.secondary)

                Button {
                    showSearch = true
                } label: {
                    HStack {
                        Image(systemName: "magnifyingglass")
                        Text("Where to?")
                        Spacer()
                    }
                    .font(.title3)
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("idle.search")

                if !model.settings.recentDestinations.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Recent").font(.headline).foregroundStyle(.secondary)
                        ForEach(model.settings.recentDestinations.prefix(4)) { d in
                            Button { Task { await go(to: d) } } label: {
                                HStack {
                                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(Palette.accent)
                                    Text(d.name).lineLimit(1)
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 10)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Button {
                    Task { await model.startDrive() }
                } label: {
                    Label("Start without a destination", systemImage: "car.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.accent)
                .accessibilityIdentifier("idle.start")

                Text("Without a destination, Droppy still maps coverage, and warns you on roads you've driven before.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if let planning {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Planning route to \(planning)…")
                    }
                }
                if let error {
                    Text(error).font(.footnote).foregroundStyle(Palette.spotty)
                }

                if let totals = model.totals, totals.trips > 0 {
                    HStack(spacing: 12) {
                        statTile("\(totals.trips)", "drives")
                        statTile("\(totals.cells)", "spots mapped")
                        statTile("\(totals.pending)", "to upload")
                    }
                }

                if let problem = model.storageProblem {
                    Text(problem).font(.footnote).foregroundStyle(Palette.dead)
                }

                Button {
                    model.session.startDemo(timeScale: 1)
                } label: {
                    Label("Try a demo drive", systemImage: "play.circle")
                }
                .padding(.top, 8)
                .accessibilityIdentifier("idle.demo")
            }
            .padding(20)
        }
        .sheet(isPresented: $showSearch) {
            DestinationSearchView { choice in
                showSearch = false
                Task {
                    switch choice {
                    case .saved(let d): await go(to: d)
                    case .item(let item): await go(to: item)
                    }
                }
            }
        }
    }

    private func statTile(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title2.bold().monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06)))
    }

    private func go(to d: SavedDestination) async {
        planning = d.name
        error = nil
        defer { planning = nil }
        do {
            let planned = try await model.routes.route(to: d)
            await model.startDrive(planned: planned, destination: d)
        } catch {
            self.error = "Couldn't plan a route to \(d.name). Starting without one."
            await model.startDrive()
        }
    }

    private func go(to item: MKMapItem) async {
        planning = item.name ?? "destination"
        error = nil
        defer { planning = nil }
        do {
            let planned = try await model.routes.route(to: item)
            await model.startDrive(planned: planned)
        } catch {
            self.error = "Couldn't plan that route. Starting without one."
            await model.startDrive()
        }
    }
}

// MARK: - Active drive

private struct ActiveDriveView: View {
    @Environment(AppModel.self) private var model
    @State private var showSearch = false
    @State private var confirmStop = false

    var body: some View {
        let session = model.session
        VStack(spacing: 12) {
            destinationBar(session)
            StatusCard(status: session.status, isDemo: session.isDemo)
            if session.route != nil {
                SignalTimelineView(segments: session.strip, minutes: session.stripMinutes,
                                   speed: session.speed, spanMeters: session.stripSpan, units: model.settings.units)
            }
            CoverageMapView()
                .clipShape(RoundedRectangle(cornerRadius: 18))
            bottomBar(session)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .sheet(isPresented: $showSearch) {
            DestinationSearchView { choice in
                showSearch = false
                Task {
                    switch choice {
                    case .saved(let d): await session.navigate(to: d)
                    case .item(let item): await session.navigate(to: item)
                    }
                }
            }
        }
        .confirmationDialog("End this drive?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("End drive", role: .destructive) { Task { await model.stopDrive() } }
        }
    }

    private func destinationBar(_ session: DriveSession) -> some View {
        HStack(spacing: 10) {
            Image(systemName: session.route == nil ? "location.circle" : "flag.checkered")
                .foregroundStyle(Palette.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.routeSource.label ?? "No destination")
                    .font(.headline)
                    .lineLimit(1)
                if session.isRouting {
                    Text("Planning route…").font(.caption).foregroundStyle(.secondary)
                } else if let err = session.routeError {
                    Text(err).font(.caption).foregroundStyle(Palette.spotty).lineLimit(2)
                } else if let route = session.route {
                    let remaining = max(0, route.length - session.progress)
                    Text("\(Phrasing.distance(remaining, units: model.settings.units)) to go")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !session.isDemo {
                Button(session.route == nil ? "Set" : "Change") { showSearch = true }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("drive.destination")
            }
        }
        .padding(.top, 6)
    }

    private func bottomBar(_ session: DriveSession) -> some View {
        HStack(spacing: 12) {
            ConnectivityPill(isOnline: session.isOnline, radio: session.radio, rtt: session.lastRTT,
                             denied: session.cellularDenied)
            Spacer()
            Button(role: .destructive) {
                if session.isDemo { Task { await model.stopDrive() } } else { confirmStop = true }
            } label: {
                Label(session.isDemo ? "End demo" : "End drive", systemImage: "stop.fill")
                    .font(.headline)
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.dead.opacity(0.85))
            .accessibilityIdentifier("drive.stop")
        }
    }
}

// MARK: - Components

struct StatusCard: View {
    var status: DriveStatus
    var isDemo: Bool

    private var tint: Color {
        switch status.kind {
        case .noRoute: return Palette.unknown
        case .clear: return Palette.good
        case .approaching: return Palette.spotty
        case .inZone, .offline: return Palette.dead
        }
    }

    private var icon: String {
        switch status.kind {
        case .noRoute: return "location.fill"
        case .clear: return "checkmark.circle.fill"
        case .approaching: return "exclamationmark.triangle.fill"
        case .inZone, .offline: return "antenna.radiowaves.left.and.right.slash"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 40)
            VStack(alignment: .leading, spacing: 6) {
                Text(status.headline)
                    .font(.title2.bold())
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier("status.headline")
                Text(status.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("status.detail")
                if let to = status.countdownTo, to > Date() {
                    Text(timerInterval: Date()...to, countsDown: true)
                        .font(.title3.monospacedDigit().bold())
                        .foregroundStyle(tint)
                } else if let from = status.countUpFrom {
                    Text(from, style: .timer)
                        .font(.title3.monospacedDigit().bold())
                        .foregroundStyle(tint)
                }
            }
            Spacer(minLength: 0)
            if isDemo {
                Text("DEMO")
                    .font(.caption2.bold())
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Capsule().fill(Palette.accent.opacity(0.25)))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18)
                .fill(tint.opacity(0.14))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(tint.opacity(0.35), lineWidth: 1))
        )
        .animation(.easeInOut(duration: 0.3), value: status.kind)
    }
}

struct ConnectivityPill: View {
    var isOnline: Bool
    var radio: String?
    var rtt: Int?
    var denied: Bool

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(denied ? Palette.spotty : (isOnline ? Palette.good : Palette.dead))
                .frame(width: 9, height: 9)
            Text(label)
                .font(.footnote.monospacedDigit())
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .accessibilityIdentifier("connectivity")
    }

    private var label: String {
        if denied { return "Cellular data is off for Droppy" }
        guard isOnline else { return "No service" }
        let tech: String
        switch radio {
        case "NR", "NRNSA": tech = "5G"
        case let r?: tech = r
        case nil: tech = "Online"
        }
        return rtt.map { "\(tech) · \($0) ms" } ?? tech
    }
}
