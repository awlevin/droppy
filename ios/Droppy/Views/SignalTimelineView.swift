import DroppyCore
import SwiftUI

/// The next ~45 minutes of road as a colored bar: green good, amber spotty,
/// red dead, gray unknown. The left edge is "now".
struct SignalTimelineView: View {
    var segments: [StripSegment]
    var minutes: Int
    var speed: Double
    var spanMeters: Double
    var units: UnitSystem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Signal ahead").font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                legend
            }
            CoverageStripBar(segments: segments, height: 14)
                .accessibilityIdentifier("timeline.bar")
            HStack {
                Text("now")
                Spacer()
                Text(midLabel)
                Spacer()
                Text(endLabel)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
    }

    private var moving: Bool { speed >= 3 }
    private var midLabel: String {
        moving ? "+\(max(1, minutes / 2)) min" : Phrasing.distance(spanMeters / 2, units: units)
    }
    private var endLabel: String {
        moving ? "+\(minutes) min" : Phrasing.distance(spanMeters, units: units)
    }

    private var legend: some View {
        HStack(spacing: 8) {
            dot(Palette.good, "good")
            dot(Palette.spotty, "spotty")
            dot(Palette.dead, "none")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    private func dot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
        }
    }
}
