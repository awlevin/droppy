import DroppyCore
import Foundation
import MapKit
import Observation

struct PlannedRoute {
    var path: RoutePath
    var destinationName: String
    var destination: Coordinate
    var expectedTravelTime: TimeInterval
}

/// Destination search (autocomplete) and driving directions via MapKit.
@MainActor
@Observable
final class RouteService {
    var query = "" {
        didSet { completer.queryFragment = query }
    }
    private(set) var completions: [MKLocalSearchCompletion] = []
    private let completer = MKLocalSearchCompleter()
    private let relay = CompleterRelay()

    init() {
        completer.resultTypes = [.address, .pointOfInterest]
        completer.delegate = relay
        relay.onResults = { [weak self] results in
            Task { @MainActor in self?.completions = results }
        }
    }

    func bias(toward c: Coordinate) {
        completer.region = MKCoordinateRegion(center: c.clLocation, latitudinalMeters: 300_000, longitudinalMeters: 300_000)
    }

    func resolve(_ completion: MKLocalSearchCompletion) async throws -> MKMapItem {
        let response = try await MKLocalSearch(request: MKLocalSearch.Request(completion: completion)).start()
        guard let item = response.mapItems.first else { throw MKError(.placemarkNotFound) }
        return item
    }

    func route(to item: MKMapItem, name: String? = nil) async throws -> PlannedRoute {
        let request = MKDirections.Request()
        request.source = MKMapItem.forCurrentLocation()
        request.destination = item
        request.transportType = .automobile
        request.requestsAlternateRoutes = false
        let response = try await MKDirections(request: request).calculate()
        guard let route = response.routes.first else { throw MKError(.directionsNotFound) }
        let pts = route.polyline.points()
        let coords = (0..<route.polyline.pointCount).map { i -> Coordinate in
            let c = pts[i].coordinate
            return Coordinate(latitude: c.latitude, longitude: c.longitude)
        }
        let target = item.placemark.coordinate
        return PlannedRoute(
            path: RoutePath(points: coords),
            destinationName: name ?? item.name ?? "Destination",
            destination: Coordinate(latitude: target.latitude, longitude: target.longitude),
            expectedTravelTime: route.expectedTravelTime
        )
    }

    func route(to saved: SavedDestination) async throws -> PlannedRoute {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: saved.coordinate.clLocation))
        item.name = saved.name
        return try await route(to: item, name: saved.name)
    }
}

/// MKLocalSearchCompleter wants an NSObject delegate; this relays to a closure.
private final class CompleterRelay: NSObject, MKLocalSearchCompleterDelegate {
    var onResults: (([MKLocalSearchCompletion]) -> Void)?

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        onResults?(completer.results)
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        onResults?([])
    }
}

extension Coordinate {
    var clLocation: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}
