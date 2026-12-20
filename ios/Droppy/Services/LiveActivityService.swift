import ActivityKit
import Foundation

/// Starts, updates and ends the drive's Live Activity. Updates are throttled:
/// iOS budgets them, and the countdowns tick on their own between updates.
@MainActor
final class LiveActivityService {
    private var activity: Activity<DriveActivityAttributes>?
    private var lastState: DriveActivityAttributes.ContentState?
    private var lastUpdate = Date.distantPast
    static let minInterval: TimeInterval = 15

    var isAvailable: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func start(destination: String?, state: DriveActivityAttributes.ContentState) {
        endAll()
        guard isAvailable else { return }
        do {
            activity = try Activity.request(
                attributes: DriveActivityAttributes(destination: destination),
                content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(600)),
                pushType: nil
            )
            lastState = state
            lastUpdate = Date()
        } catch {
            activity = nil
        }
    }

    /// Sends `state` if it changed meaningfully or enough time passed.
    func update(_ state: DriveActivityAttributes.ContentState) {
        guard let activity, state != lastState else { return }
        let modeChanged = state.mode != lastState?.mode || state.isOnline != lastState?.isOnline
        guard modeChanged || Date().timeIntervalSince(lastUpdate) >= Self.minInterval else { return }
        lastState = state
        lastUpdate = Date()
        Task {
            await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(600)))
        }
    }

    func end(final state: DriveActivityAttributes.ContentState?) {
        guard let activity else { return }
        self.activity = nil
        lastState = nil
        Task {
            await activity.end(state.map { ActivityContent(state: $0, staleDate: nil) }, dismissalPolicy: .immediate)
        }
    }

    /// Ends activities left over from a previous run (e.g. the app was killed).
    func endAll() {
        for a in Activity<DriveActivityAttributes>.activities {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
        activity = nil
    }
}
