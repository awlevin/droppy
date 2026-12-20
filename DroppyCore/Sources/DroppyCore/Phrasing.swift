import Foundation

public enum UnitSystem: String, Codable, Sendable {
    case imperial, metric
}

/// Human-facing text for alerts, notifications and speech. Kept in one place so
/// the banner, the Live Activity and the spoken voice all say the same thing.
public enum Phrasing {
    public static func distance(_ meters: Double, units: UnitSystem) -> String {
        switch units {
        case .imperial:
            let miles = meters / 1_609.344
            if miles < 0.1 { return "\(Int((meters * 3.28084 / 50).rounded()) * 50) ft" }
            if miles < 10 { return String(format: "%.1f mi", miles) }
            return "\(Int(miles.rounded())) mi"
        case .metric:
            if meters < 1_000 { return "\(Int((meters / 50).rounded()) * 50) m" }
            if meters < 10_000 { return String(format: "%.1f km", meters / 1_000) }
            return "\(Int((meters / 1_000).rounded())) km"
        }
    }

    /// "40 sec", "4 min", "1 hr 12 min".
    public static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 60 { return "\(max(5, Int((s / 5).rounded()) * 5)) sec" }
        let minutes = Int((s / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) hr" : "\(h) hr \(m) min"
    }

    /// Compact form for tight spaces like the Dynamic Island: "40s", "4m", "1h12".
    public static func shortDuration(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 60 { return "\(Int(s))s" }
        let minutes = Int((s / 60).rounded())
        if minutes < 60 { return "\(minutes)m" }
        return String(format: "%dh%02d", minutes / 60, minutes % 60)
    }

    public static func spokenDuration(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 50 {
            let secs = max(10, Int((s / 10).rounded()) * 10)
            return "\(secs) seconds"
        }
        let minutes = max(1, Int((s / 60).rounded()))
        if minutes == 1 { return "a minute" }
        if minutes < 60 { return "\(minutes) minutes" }
        let h = minutes / 60, m = minutes % 60
        let hours = h == 1 ? "an hour" : "\(h) hours"
        return m == 0 ? hours : "\(hours) and \(m) minutes"
    }

    public struct AlertText: Sendable, Equatable {
        public var title: String
        public var body: String
        public var spoken: String
    }

    public static func text(for alert: DriveAlert, units: UnitSystem) -> AlertText {
        switch alert {
        case .deadZoneAhead(let w):
            let source = w.confirmedByDrives ? "Confirmed by past drives." : "Based on the carrier's FCC map."
            if w.isFinal {
                return AlertText(
                    title: "Signal dropping in \(duration(w.secondsAway))",
                    body: "Back in about \(duration(w.durationSeconds)) (\(distance(w.lengthMeters, units: units))).",
                    spoken: "Signal dropping in \(spokenDuration(w.secondsAway)). Back in about \(spokenDuration(w.durationSeconds))."
                )
            }
            return AlertText(
                title: "Dead zone in \(duration(w.secondsAway))",
                body: "No signal for about \(duration(w.durationSeconds)) (\(distance(w.lengthMeters, units: units))). \(source)",
                spoken: "Heads up. Signal drops in about \(spokenDuration(w.secondsAway)), for about \(spokenDuration(w.durationSeconds))."
            )
        case .backOnline(let offline):
            return AlertText(
                title: "Back in service",
                body: "You were without signal for \(duration(offline)).",
                spoken: "You're back in service."
            )
        }
    }
}
