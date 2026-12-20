import DroppyCore
import DroppyStore
import Foundation

/// Uploads samples to the shared map, keeping each trip's start and end on the
/// phone (PrivacyFilter). Safe to call often; it does nothing when there's
/// nothing to send.
@MainActor
final class Uploader {
    private let store: DroppyStore
    private let settings: AppSettings
    private var running = false
    private var tripCache: [UUID: TripRecord] = [:]
    private(set) var lastResult: Date?
    private(set) var lastError: String?

    init(store: DroppyStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
    }

    /// - Parameters:
    ///   - activeTrip: the trip in progress, if any.
    ///   - position: where the phone is now.
    func run(activeTrip: UUID?, position: Coordinate?) async {
        guard settings.shareData, let base = settings.serverURL, !running else { return }
        running = true
        defer { running = false }
        let api = APIClient(baseURL: base)
        let filter = PrivacyFilter(radius: settings.privacyRadius)

        for _ in 0..<10 { // at most 10 batches per run
            guard let pending = try? await store.pendingSamples(limit: 500), !pending.isEmpty else { return }
            var upload: [ProbeSample] = []
            var local: [UUID] = []
            for s in pending {
                guard let trip = await trip(s.tripId) else { local.append(s.id); continue }
                let isActive = s.tripId == activeTrip
                let decision = filter.decide(s.coordinate, tripStart: trip.start,
                                             current: isActive ? position : nil,
                                             tripEnd: isActive ? nil : (trip.end ?? trip.start))
                switch decision {
                case .upload: upload.append(s)
                case .keepLocal: local.append(s.id)
                case .hold: break
                }
            }
            try? await store.mark(local, as: .localOnly)
            guard !upload.isEmpty else { return }
            do {
                _ = try await api.upload(SampleUpload(deviceId: settings.deviceId, app: APIClient.appIdentifier, samples: upload))
                try? await store.mark(upload.map(\.id), as: .uploaded)
                lastResult = Date()
                lastError = nil
            } catch {
                lastError = error.localizedDescription
                return
            }
            // Everything left was on hold; stop instead of re-reading the same rows.
            if upload.count + local.count < pending.count { return }
        }
    }

    private func trip(_ id: UUID) async -> TripRecord? {
        if let t = tripCache[id], t.endedAt != nil { return t }
        let t = try? await store.trip(id: id)
        tripCache[id] = t
        return t
    }
}
