import CoreLocation
import DroppyCore
import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var page = 0
    @State private var locationStatus: CLAuthorizationStatus = .notDetermined
    @State private var notificationsAllowed = false

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                welcome.tag(0)
                carrier.tag(1)
                permissions.tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            Button(action: next) {
                Text(page < 2 ? "Continue" : "Start using Droppy")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.accent)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .accessibilityIdentifier("onboarding.continue")
        }
        .background(Color(red: 0.04, green: 0.07, blue: 0.12).ignoresSafeArea())
        .onAppear {
            locationStatus = model.gps.authorization
            model.gps.onAuthorizationChange = { locationStatus = $0 }
        }
    }

    private func next() {
        if page < 2 {
            withAnimation { page += 1 }
        } else {
            model.settings.onboardingComplete = true
        }
    }

    private var welcome: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                .font(.system(size: 64, weight: .semibold))
                .foregroundStyle(Palette.accent)
            Text("Know before your call drops")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 14) {
                bullet("speaker.wave.2.fill", "A heads-up a few minutes before you lose signal, and how long it'll last.")
                bullet("map.fill", "Predictions from carrier coverage maps and real drives, including yours.")
                bullet("point.3.connected.trianglepath.dotted", "Every drive sharpens the map, for you and everyone else.")
            }
            .padding(.horizontal, 8)
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 28)
    }

    private var carrier: some View {
        let settings = model.settings
        return VStack(alignment: .leading, spacing: 16) {
            Spacer().frame(height: 40)
            Text("Your network")
                .font(.largeTitle.bold())
            Text("Coverage depends on the network your phone uses. Prepaid brands use one of the big three.")
                .foregroundStyle(.secondary)
            VStack(spacing: 10) {
                ForEach(Carrier.allCases) { c in
                    Button {
                        settings.carrier = c
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.displayName).font(.headline)
                                if let hint = c.mvnoHint {
                                    Text(hint).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                }
                            }
                            Spacer()
                            Image(systemName: settings.carrier == c ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(settings.carrier == c ? Palette.accent : .secondary)
                                .font(.title3)
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("carrier.\(c.rawValue)")
                }
            }
            Spacer()
        }
        .padding(.horizontal, 24)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer().frame(height: 40)
            Text("Two permissions")
                .font(.largeTitle.bold())
            permissionRow(
                icon: "location.fill",
                title: "Location during drives",
                detail: "To know what's ahead of you on the road. Only used while a drive is running.",
                granted: locationStatus == .authorizedWhenInUse || locationStatus == .authorizedAlways,
                action: { model.gps.requestWhenInUse() },
                id: "permission.location"
            )
            permissionRow(
                icon: "bell.badge.fill",
                title: "Notifications",
                detail: "For the warnings. Droppy also speaks them, so you can keep your eyes on the road.",
                granted: notificationsAllowed,
                action: { Task { notificationsAllowed = await model.alerts.requestAuthorization() } },
                id: "permission.notifications"
            )
            Text("Your trips stay on your phone. Only anonymous signal readings are shared, never the first or last \(Phrasing.distance(model.settings.privacyRadius, units: model.settings.units)) of a drive.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 24)
        .task { await model.alerts.refreshAuthorization(); notificationsAllowed = model.alerts.notificationsAllowed }
    }

    private func bullet(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).foregroundStyle(Palette.accent).frame(width: 26)
            Text(text).foregroundStyle(.secondary)
        }
    }

    private func permissionRow(icon: String, title: String, detail: String, granted: Bool,
                               action: @escaping () -> Void, id: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(Palette.accent).frame(width: 32)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                if granted {
                    Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.good).font(.subheadline.bold())
                } else {
                    Button("Allow", action: action)
                        .buttonStyle(.bordered)
                        .tint(Palette.accent)
                        .accessibilityIdentifier(id)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
    }
}
