import DroppyCore
import SwiftUI

/// Colors shared by the app and the Live Activity.
enum Palette {
    static let good = Color(red: 0.20, green: 0.78, blue: 0.47)
    static let spotty = Color(red: 0.98, green: 0.74, blue: 0.18)
    static let dead = Color(red: 0.96, green: 0.30, blue: 0.30)
    static let unknown = Color.gray.opacity(0.45)
    static let accent = Color(red: 0.20, green: 0.78, blue: 0.89)
    static let background = Color(red: 0.04, green: 0.07, blue: 0.12)

    static func color(for state: CoverageState) -> Color {
        switch state {
        case .good: return good
        case .spotty: return spotty
        case .dead: return dead
        case .unknown: return unknown
        }
    }
}

/// A horizontal bar showing coverage ahead, left = now.
struct CoverageStripBar: View {
    var segments: [StripSegment]
    var height: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.unknown)
                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                    Rectangle()
                        .fill(Palette.color(for: seg.state))
                        .frame(width: max(1, geo.size.width * (seg.to - seg.from)))
                        .offset(x: geo.size.width * seg.from)
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(Self.accessibilitySummary(segments))
    }

    static func accessibilitySummary(_ segments: [StripSegment]) -> String {
        let dead = segments.filter { $0.state == .dead }
        if dead.isEmpty { return "No dead zones ahead" }
        return "\(dead.count) dead zone\(dead.count == 1 ? "" : "s") ahead"
    }
}
