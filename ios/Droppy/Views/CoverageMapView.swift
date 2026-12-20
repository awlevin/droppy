import DroppyCore
import MapKit
import SwiftUI

/// The route ahead colored by predicted coverage, plus mapped dead/spotty spots
/// near the driver.
struct CoverageMapView: View {
    @Environment(AppModel.self) private var model
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var following = true
    @State private var cells: [CellOverlay] = []
    @State private var lastCellRefresh: (Date, Coordinate)?

    struct CellOverlay: Identifiable {
        let id: String
        let corners: [CLLocationCoordinate2D]
        let state: CoverageState
    }

    var body: some View {
        let session = model.session
        Map(position: $camera, interactionModes: .all) {
            if let route = session.route {
                // Already driven: muted.
                if session.progress > 0 {
                    MapPolyline(coordinates: route.slice(from: max(0, session.progress - 30_000), to: session.progress).map(\.clLocation))
                        .stroke(.gray.opacity(0.5), lineWidth: 4)
                }
                // Ahead: colored by prediction, on a dark casing so it reads over terrain.
                if let first = session.profile.slices.first, let last = session.profile.slices.last {
                    MapPolyline(coordinates: route.slice(from: first.start, to: last.end).map(\.clLocation))
                        .stroke(.black.opacity(0.55), style: StrokeStyle(lineWidth: 10, lineCap: .round))
                }
                ForEach(Array(session.profile.slices.enumerated()), id: \.offset) { _, slice in
                    MapPolyline(coordinates: route.slice(from: slice.start, to: slice.end).map(\.clLocation))
                        .stroke(slice.state == .unknown ? Color.white.opacity(0.55) : Palette.color(for: slice.state),
                                style: StrokeStyle(lineWidth: 6, lineCap: .round))
                }
                // Beyond the prediction horizon.
                if session.profile.end < route.length {
                    MapPolyline(coordinates: route.slice(from: session.profile.end, to: route.length).map(\.clLocation))
                        .stroke(Palette.accent.opacity(0.4), lineWidth: 4)
                }
            } else if session.breadcrumbs.count > 1 {
                MapPolyline(coordinates: session.breadcrumbs.map(\.clLocation))
                    .stroke(Palette.accent.opacity(0.7), lineWidth: 4)
            }
            ForEach(cells) { cell in
                MapPolygon(coordinates: cell.corners)
                    .foregroundStyle(Palette.color(for: cell.state).opacity(0.28))
            }
            if session.isDemo, let fix = session.lastFix {
                Annotation("You", coordinate: fix.coordinate.clLocation) {
                    Image(systemName: "location.north.circle.fill")
                        .font(.title)
                        .foregroundStyle(.white, Palette.accent)
                        .rotationEffect(.degrees(fix.course ?? 0))
                }
            } else {
                UserAnnotation()
            }
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            // A pan or zoom by the user stops auto-follow until they tap re-center.
            if camera.positionedByUser { following = false }
            refreshCells(around: context.region.center.droppy, force: false)
        }
        .overlay(alignment: .topTrailing) {
            if !following {
                Button {
                    following = true
                    recenter(animated: true)
                } label: {
                    Image(systemName: "location.fill")
                        .padding(10)
                        .background(Circle().fill(.ultraThinMaterial))
                }
                .padding(10)
            }
        }
        .onChange(of: session.lastFix) { _, _ in
            if following { recenter(animated: true) }
            if let c = session.lastFix?.coordinate { refreshCells(around: c, force: false) }
        }
        .onChange(of: session.coverageVersion) { _, _ in
            if let c = session.lastFix?.coordinate { refreshCells(around: c, force: true) }
        }
        .onAppear { recenter(animated: false) }
        .accessibilityIdentifier("drive.map")
    }

    /// North-up view of the next stretch of road (or around the driver without a route).
    private func recenter(animated: Bool) {
        let session = model.session
        guard let fix = session.lastFix else { return }
        var center = fix.coordinate
        var span = 18_000.0
        if let route = session.route {
            let ahead = min(route.length, session.progress + 7_000)
            center = Geo.interpolate(fix.coordinate, route.coordinate(at: ahead), fraction: 0.5)
            span = 22_000
        }
        let region = MKCoordinateRegion(center: center.clLocation, latitudinalMeters: span, longitudinalMeters: span)
        if animated {
            withAnimation(.easeInOut(duration: 0.8)) { camera = .region(region) }
        } else {
            camera = .region(region)
        }
    }

    private func refreshCells(around center: Coordinate, force: Bool) {
        if !force, let last = lastCellRefresh, Date().timeIntervalSince(last.0) < 10,
           Geo.distance(last.1, center) < 3_000 {
            return
        }
        lastCellRefresh = (Date(), center)
        let box = GeoBox(minLatitude: center.latitude, maxLatitude: center.latitude,
                         minLongitude: center.longitude, maxLongitude: center.longitude).expanded(by: 12_000)
        cells = model.session.index.knownCells(in: box, limit: 1_500)
            .filter { $0.estimate.state == .dead || $0.estimate.state == .spotty }
            .compactMap { item in
                guard let b = Geohash.bounds(item.cell) else { return nil }
                return CellOverlay(id: item.cell, corners: [
                    CLLocationCoordinate2D(latitude: b.minLatitude, longitude: b.minLongitude),
                    CLLocationCoordinate2D(latitude: b.minLatitude, longitude: b.maxLongitude),
                    CLLocationCoordinate2D(latitude: b.maxLatitude, longitude: b.maxLongitude),
                    CLLocationCoordinate2D(latitude: b.maxLatitude, longitude: b.minLongitude),
                ], state: item.estimate.state)
            }
    }
}

extension CLLocationCoordinate2D {
    var droppy: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }
}
