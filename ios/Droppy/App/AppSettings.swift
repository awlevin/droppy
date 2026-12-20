import DroppyCore
import Foundation
import Observation

struct SavedDestination: Codable, Hashable, Identifiable {
    var name: String
    var latitude: Double
    var longitude: Double
    var id: String { "\(name)|\(latitude)|\(longitude)" }
    var coordinate: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }
}

/// User preferences, persisted in UserDefaults.
@Observable
final class AppSettings {
    private let defaults: UserDefaults

    var onboardingComplete: Bool { didSet { defaults.set(onboardingComplete, forKey: Keys.onboarding) } }
    var carrier: Carrier { didSet { defaults.set(carrier.rawValue, forKey: Keys.carrier) } }
    /// Early warning, in minutes of driving.
    var earlyWarningMinutes: Int { didSet { defaults.set(earlyWarningMinutes, forKey: Keys.early) } }
    var finalWarning: Bool { didSet { defaults.set(finalWarning, forKey: Keys.final) } }
    var speakAlerts: Bool { didSet { defaults.set(speakAlerts, forKey: Keys.speak) } }
    var announceBackOnline: Bool { didSet { defaults.set(announceBackOnline, forKey: Keys.backOnline) } }
    var shareData: Bool { didSet { defaults.set(shareData, forKey: Keys.share) } }
    var privacyRadius: Double { didSet { defaults.set(privacyRadius, forKey: Keys.privacy) } }
    /// Overrides the server URL baked in at build time. Empty = use the built-in one.
    var serverOverride: String { didSet { defaults.set(serverOverride, forKey: Keys.server) } }
    var recentDestinations: [SavedDestination] {
        didSet { defaults.set(try? JSONEncoder().encode(recentDestinations), forKey: Keys.recents) }
    }
    let deviceId: UUID

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        onboardingComplete = defaults.bool(forKey: Keys.onboarding)
        carrier = defaults.string(forKey: Keys.carrier).flatMap(Carrier.init(rawValue:)) ?? .verizon
        earlyWarningMinutes = defaults.object(forKey: Keys.early) as? Int ?? 3
        finalWarning = defaults.object(forKey: Keys.final) as? Bool ?? true
        speakAlerts = defaults.object(forKey: Keys.speak) as? Bool ?? true
        announceBackOnline = defaults.object(forKey: Keys.backOnline) as? Bool ?? true
        shareData = defaults.object(forKey: Keys.share) as? Bool ?? true
        privacyRadius = defaults.object(forKey: Keys.privacy) as? Double ?? 400
        serverOverride = defaults.string(forKey: Keys.server) ?? ""
        recentDestinations = defaults.data(forKey: Keys.recents)
            .flatMap { try? JSONDecoder().decode([SavedDestination].self, from: $0) } ?? []
        if let id = defaults.string(forKey: Keys.device).flatMap(UUID.init(uuidString:)) {
            deviceId = id
        } else {
            deviceId = UUID()
            defaults.set(deviceId.uuidString, forKey: Keys.device)
        }
    }

    var alertSettings: AlertSettings {
        var s = AlertSettings()
        s.leadTimes = [TimeInterval(earlyWarningMinutes * 60)] + (finalWarning ? [30] : [])
        s.announceBackOnline = announceBackOnline
        return s
    }

    var units: UnitSystem {
        Locale.current.measurementSystem == .metric ? .metric : .imperial
    }

    /// The server to talk to, or nil if none is configured.
    var serverURL: URL? {
        let raw = serverOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (Bundle.main.object(forInfoDictionaryKey: "DroppyServerURL") as? String ?? "")
            : serverOverride
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), url.scheme == "https" || url.scheme == "http" else {
            return nil
        }
        return url
    }

    func remember(_ destination: SavedDestination) {
        var list = recentDestinations.filter {
            $0.name != destination.name && Geo.distance($0.coordinate, destination.coordinate) > 200
        }
        list.insert(destination, at: 0)
        recentDestinations = Array(list.prefix(8))
    }

    private enum Keys {
        static let onboarding = "onboardingComplete"
        static let carrier = "carrier"
        static let early = "earlyWarningMinutes"
        static let final = "finalWarning"
        static let speak = "speakAlerts"
        static let backOnline = "announceBackOnline"
        static let share = "shareData"
        static let privacy = "privacyRadius"
        static let server = "serverOverride"
        static let recents = "recentDestinations"
        static let device = "deviceId"
    }
}
