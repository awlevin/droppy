import ActivityKit
import DroppyCore
import SwiftUI
import WidgetKit

struct DriveLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DriveActivityAttributes.self) { context in
            LockScreenView(state: context.state, destination: context.attributes.destination)
                .activityBackgroundTint(Color(red: 0.05, green: 0.09, blue: 0.15))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: s.symbol)
                        .font(.title2)
                        .foregroundStyle(s.tint)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    CountdownText(state: s)
                        .font(.title3.monospacedDigit().bold())
                        .foregroundStyle(s.tint)
                        .frame(maxWidth: 90)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(s.headline).font(.headline).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(s.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        if !s.strip.isEmpty {
                            CoverageStripBar(segments: s.strip, height: 8)
                            HStack {
                                Text("now")
                                Spacer()
                                Text("+\(s.stripMinutes) min")
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: s.symbol).foregroundStyle(s.tint)
            } compactTrailing: {
                CountdownText(state: s, compact: true)
                    .monospacedDigit()
                    .foregroundStyle(s.tint)
                    .frame(maxWidth: 52)
            } minimal: {
                Image(systemName: s.symbol).foregroundStyle(s.tint)
            }
        }
    }
}

private struct LockScreenView: View {
    let state: DriveActivityAttributes.ContentState
    let destination: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: state.symbol).foregroundStyle(state.tint)
                Text(state.headline).font(.headline).lineLimit(1)
                Spacer()
                CountdownText(state: state)
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(state.tint)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 100, alignment: .trailing)
            }
            Text(state.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            if !state.strip.isEmpty {
                CoverageStripBar(segments: state.strip, height: 10)
                HStack {
                    Text("now")
                    Spacer()
                    if let destination { Text(destination).lineLimit(1) }
                    Spacer()
                    Text("+\(state.stripMinutes) min")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .padding(16)
    }
}

/// Ticks on its own between updates, so the countdown stays live without
/// spending the Live Activity update budget.
private struct CountdownText: View {
    let state: DriveActivityAttributes.ContentState
    var compact = false

    var body: some View {
        if let to = state.countdownTo, to > Date() {
            Text(timerInterval: Date()...to, countsDown: true, showsHours: false)
        } else if let from = state.countUpFrom {
            Text(from, style: .timer)
        } else {
            Text(compact ? (state.isOnline ? "OK" : "—") : (state.mode == .clear ? "Clear" : ""))
        }
    }
}

extension DriveActivityAttributes.ContentState {
    var tint: Color {
        switch mode {
        case .noRoute: return .gray
        case .clear: return Palette.good
        case .approaching: return Palette.spotty
        case .inZone, .offline: return Palette.dead
        }
    }

    var symbol: String {
        switch mode {
        case .noRoute: return "location.fill"
        case .clear: return "antenna.radiowaves.left.and.right"
        case .approaching: return "exclamationmark.triangle.fill"
        case .inZone, .offline: return "antenna.radiowaves.left.and.right.slash"
        }
    }
}
