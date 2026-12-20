import MapKit
import SwiftUI

enum DestinationChoice {
    case saved(SavedDestination)
    case item(MKMapItem)
}

struct DestinationSearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var resolving = false
    @State private var error: String?
    var onChoose: (DestinationChoice) -> Void

    var body: some View {
        @Bindable var routes = model.routes
        NavigationStack {
            List {
                if routes.query.isEmpty, !model.settings.recentDestinations.isEmpty {
                    Section("Recent") {
                        ForEach(model.settings.recentDestinations) { d in
                            Button { onChoose(.saved(d)) } label: {
                                Label(d.name, systemImage: "clock.arrow.circlepath")
                            }
                        }
                    }
                }
                if !routes.completions.isEmpty {
                    Section {
                        ForEach(routes.completions, id: \.self) { c in
                            Button { choose(c) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.title).foregroundStyle(.primary)
                                    if !c.subtitle.isEmpty {
                                        Text(c.subtitle).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                if let error {
                    Text(error).foregroundStyle(Palette.spotty)
                }
            }
            .overlay {
                if resolving { ProgressView() }
            }
            .searchable(text: $routes.query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Town, address or place")
            .navigationTitle("Where to?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear {
                if let c = model.session.lastFix?.coordinate ?? model.gps.lastKnown.map({ LocationService.fix(from: $0).coordinate }) {
                    routes.bias(toward: c)
                }
            }
            .onDisappear { routes.query = "" }
        }
    }

    private func choose(_ completion: MKLocalSearchCompletion) {
        resolving = true
        error = nil
        Task {
            defer { resolving = false }
            do {
                let item = try await model.routes.resolve(completion)
                if let name = item.name {
                    let c = item.placemark.coordinate
                    model.settings.remember(SavedDestination(name: name, latitude: c.latitude, longitude: c.longitude))
                }
                onChoose(.item(item))
            } catch {
                self.error = "Couldn't find that place. Check your signal and try again."
            }
        }
    }
}
