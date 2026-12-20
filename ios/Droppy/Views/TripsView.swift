import DroppyCore
import DroppyStore
import MapKit
import SwiftUI

struct TripsView: View {
    @Environment(AppModel.self) private var model
    @State private var trips: [TripRecord] = []
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            List {
                if loaded && trips.isEmpty {
                    ContentUnavailableView("No drives yet", systemImage: "car",
                                           description: Text("Drives you take with Droppy show up here, with every spot you lost signal."))
                }
                ForEach(trips) { trip in
                    NavigationLink(value: trip.id) {
                        TripRow(trip: trip, units: model.settings.units)
                    }
                }
                .onDelete { offsets in
                    let doomed = offsets.map { trips[$0] }
                    trips.remove(atOffsets: offsets)
                    Task {
                        for t in doomed where t.id != model.session.tripId { try? await model.store.deleteTrip(id: t.id) }
                        await model.refreshTotals()
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.background.ignoresSafeArea())
            .navigationTitle("Trips")
            .navigationDestination(for: UUID.self) { id in
                TripDetailView(tripId: id)
            }
            .task(id: model.session.isActive) { await load() }
            .refreshable { await load() }
        }
    }

    private func load() async {
        trips = (try? await model.store.trips()) ?? []
        loaded = true
    }
}

private struct TripRow: View {
    var trip: TripRecord
    var units: UnitSystem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(trip.destination ?? "Drive").font(.headline).lineLimit(1)
                Spacer()
                if trip.endedAt == nil {
                    Text("LIVE").font(.caption2.bold()).foregroundStyle(Palette.accent)
                }
            }
            Text(trip.startedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 14) {
                Label(Phrasing.distance(trip.stats.distance, units: units), systemImage: "road.lanes")
                Label(Phrasing.duration((trip.endedAt ?? Date()).timeIntervalSince(trip.startedAt)), systemImage: "clock")
                Label(trip.stats.drops == 0 ? "No drops"
                        : "\(trip.stats.drops) · \(Phrasing.duration(trip.stats.offlineSeconds))",
                      systemImage: "antenna.radiowaves.left.and.right.slash")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

struct TripDetailView: View {
    @Environment(AppModel.self) private var model
    let tripId: UUID
    @State private var trip: TripRecord?
    @State private var points: [Coordinate] = []
    @State private var samples: [ProbeSample] = []
    @State private var camera: MapCameraPosition = .automatic

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Map(position: $camera) {
                    if points.count > 1 {
                        MapPolyline(coordinates: points.map(\.clLocation))
                            .stroke(Palette.accent.opacity(0.6), lineWidth: 4)
                    }
                    ForEach(samples.filter { !$0.outcome.isConnected || $0.outcome == .slow }) { s in
                        Annotation("", coordinate: s.coordinate.clLocation) {
                            Circle()
                                .fill(s.outcome == .slow ? Palette.spotty : Palette.dead)
                                .frame(width: 8, height: 8)
                        }
                    }
                }
                .frame(height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 16))

                if let trip {
                    let units = model.settings.units
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        stat("Distance", Phrasing.distance(trip.stats.distance, units: units))
                        stat("Duration", Phrasing.duration((trip.endedAt ?? Date()).timeIntervalSince(trip.startedAt)))
                        stat("Times signal dropped", "\(trip.stats.drops)")
                        stat("Time without signal", trip.stats.drops == 0 ? "None" : Phrasing.duration(trip.stats.offlineSeconds))
                        stat("Longest outage", trip.stats.drops == 0 ? "None" : Phrasing.duration(trip.stats.longestOutage))
                        stat("Readings", "\(trip.stats.samples)")
                    }
                    Text("Red dots are where a connection failed; amber where it was very slow.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .background(Palette.background.ignoresSafeArea())
        .navigationTitle(trip?.destination ?? "Drive")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            trip = try? await model.store.trip(id: tripId)
            points = (try? await model.store.tripPoints(tripId: tripId)) ?? []
            samples = (try? await model.store.samples(tripId: tripId)) ?? []
            if let box = GeoBox(points: points) {
                let span = max(Geo.distance(Coordinate(latitude: box.minLatitude, longitude: box.minLongitude),
                                            Coordinate(latitude: box.maxLatitude, longitude: box.maxLongitude)) * 1.2, 2_000)
                camera = .region(MKCoordinateRegion(center: box.center.clLocation, latitudinalMeters: span, longitudinalMeters: span))
            }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold().monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06)))
    }
}
