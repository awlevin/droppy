import DroppyCore
import DroppyStore
import Foundation

/// Keeps the coverage index stocked with tiles: memory first, then the on-disk
/// cache, then the server. Prefetching the whole route at the start of a drive
/// matters: once you're in the mountains there may be no signal to fetch with.
@MainActor
final class TileService {
    private let store: DroppyStore
    private let index: CoverageIndex
    private let settings: AppSettings
    private var inFlight = Set<String>()
    private var ownLoaded = Set<String>()
    private var lastNetworkAttempt: [String: Date] = [:]
    /// Called after tiles land, so the drive can rebuild its profile.
    var onChange: (() -> Void)?
    /// When set (demo drives), tiles come from here and never from the network.
    var offline = false

    static let freshFor: TimeInterval = 12 * 3600
    static let retryAfter: TimeInterval = 90
    static let batchSize = 64

    init(store: DroppyStore, index: CoverageIndex, settings: AppSettings) {
        self.store = store
        self.index = index
        self.settings = settings
    }

    private var api: APIClient { APIClient(baseURL: settings.serverURL) }

    /// Drops in-memory state, e.g. after the carrier changes.
    func reset() {
        inFlight.removeAll()
        ownLoaded.removeAll()
        lastNetworkAttempt.removeAll()
    }

    func ensure(_ ids: [String], allowNetwork: Bool = true) async {
        let carrier = index.carrier
        var changed = false
        var needNetwork: [String] = []
        let now = Date()

        for id in ids {
            // The phone's own passes for this tile, once per session.
            if !ownLoaded.contains(id) {
                ownLoaded.insert(id)
                if let own = try? await store.ownPasses(tile: id, carrier: carrier), !own.isEmpty {
                    index.mergeOwnPasses(own)
                    changed = true
                }
            }
            var fetchedAt = index.tile(id)?.fetchedAt
            if fetchedAt == nil, let cached = try? await store.cachedTile(id, carrier: carrier),
               let dto = try? JSONDecoder().decode(TilesResponse.TileDTO.self, from: cached.payload),
               let tile = dto.coverageTile(carrier: carrier, fetchedAt: cached.fetchedAt) {
                index.insert(tile)
                fetchedAt = cached.fetchedAt
                changed = true
            }
            let stale = fetchedAt.map { now.timeIntervalSince($0) > Self.freshFor } ?? true
            let recentlyTried = lastNetworkAttempt[id].map { now.timeIntervalSince($0) < Self.retryAfter } ?? false
            if stale, !recentlyTried, !inFlight.contains(id) { needNetwork.append(id) }
        }
        if changed { onChange?() }

        guard allowNetwork, !offline, settings.serverURL != nil, !needNetwork.isEmpty else { return }
        for batch in stride(from: 0, to: needNetwork.count, by: Self.batchSize).map({
            Array(needNetwork[$0..<min($0 + Self.batchSize, needNetwork.count)])
        }) {
            batch.forEach { inFlight.insert($0); lastNetworkAttempt[$0] = now }
            defer { batch.forEach { inFlight.remove($0) } }
            do {
                let dtos = try await api.tiles(batch, carrier: carrier)
                guard index.carrier == carrier else { return } // carrier changed mid-flight
                let fetched = Date()
                for dto in dtos {
                    guard let tile = dto.coverageTile(carrier: carrier, fetchedAt: fetched) else { continue }
                    index.insert(tile)
                    if let payload = try? JSONEncoder().encode(dto) {
                        try? await store.saveTile(dto.tile, carrier: carrier, payload: payload, fetchedAt: fetched)
                    }
                }
                onChange?()
            } catch {
                // Offline or server trouble: keep whatever is cached; retry later.
                return
            }
        }
    }
}
