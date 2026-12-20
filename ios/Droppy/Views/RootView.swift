import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.settings.onboardingComplete {
            TabView {
                DriveView()
                    .tabItem { Label("Drive", systemImage: "car.fill") }
                TripsView()
                    .tabItem { Label("Trips", systemImage: "map") }
                SettingsView()
                    .tabItem { Label("Settings", systemImage: "gearshape") }
            }
            .tint(Palette.accent)
        } else {
            OnboardingView()
        }
    }
}
