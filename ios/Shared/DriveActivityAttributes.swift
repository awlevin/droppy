import ActivityKit
import DroppyCore
import Foundation

/// Live Activity shown on the Lock Screen and in the Dynamic Island during a drive.
/// Compiled into both the app and the widget extension.
struct DriveActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Mode: String, Codable, Hashable {
            /// No route known, so no predictions. Still logging.
            case noRoute
            /// No dead zones within the horizon.
            case clear
            /// A dead zone is coming up.
            case approaching
            /// No signal right now, and we know roughly when it comes back.
            case inZone
            /// No signal right now, in a spot we didn't predict.
            case offline
        }

        var mode: Mode
        var headline: String
        var detail: String
        /// Countdown target: when the next dead zone starts, or when signal returns.
        var countdownTo: Date?
        /// Count-up origin: when signal was lost (for unpredicted outages).
        var countUpFrom: Date?
        /// Coverage over the next `stripMinutes` minutes, as 0...1 segments.
        var strip: [StripSegment]
        var stripMinutes: Int
        var isOnline: Bool
        var radio: String?
    }

    var destination: String?
}

extension CoverageState {
    var symbolName: String {
        switch self {
        case .good: return "antenna.radiowaves.left.and.right"
        case .spotty: return "wifi.exclamationmark"
        case .dead: return "antenna.radiowaves.left.and.right.slash"
        case .unknown: return "questionmark"
        }
    }
}
