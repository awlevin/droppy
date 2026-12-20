import DroppyCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var serverCheck: String?
    @State private var confirmDelete = false

    var body: some View {
        @Bindable var settings = model.settings
        let units = settings.units
        NavigationStack {
            Form {
                Section {
                    Picker("Network", selection: $settings.carrier) {
                        ForEach(Carrier.allCases) { c in Text(c.displayName).tag(c) }
                    }
                    .disabled(model.session.isActive)
                    .accessibilityIdentifier("settings.carrier")
                    if let hint = settings.carrier.mvnoHint {
                        Text(hint).font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Network")
                } footer: {
                    if model.session.isActive { Text("End the drive to change networks.") }
                }

                Section("Warnings") {
                    Stepper(value: $settings.earlyWarningMinutes, in: 1...10) {
                        LabeledContent("Early warning", value: "\(settings.earlyWarningMinutes) min ahead")
                    }
                    Toggle("Final warning 30 sec before", isOn: $settings.finalWarning)
                    Toggle("Speak warnings", isOn: $settings.speakAlerts)
                    Toggle("Tell me when service returns", isOn: $settings.announceBackOnline)
                    Button("Hear a sample warning") {
                        model.alerts.say("Heads up. Signal drops in about \(settings.earlyWarningMinutes) minutes, for about 11 minutes.")
                    }
                }

                Section {
                    Toggle("Share anonymous coverage readings", isOn: $settings.shareData)
                    Stepper(value: $settings.privacyRadius, in: 200...1_500, step: 100) {
                        LabeledContent("Keep trip ends private", value: Phrasing.distance(settings.privacyRadius, units: units))
                    }
                } header: {
                    Text("Coverage map")
                } footer: {
                    Text("Shared readings are a place, a time and whether a connection worked. No account and no name, and nothing from the first or last stretch of a drive.")
                }

                Section {
                    LabeledContent("Server", value: settings.serverURL?.host ?? "Not configured")
                    TextField("Custom server URL (optional)", text: $settings.serverOverride)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    Button("Test connection") {
                        Task { await testServer() }
                    }
                    .disabled(settings.serverURL == nil)
                    if let serverCheck {
                        Text(serverCheck).font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Server")
                } footer: {
                    Text("Without a server Droppy still works from your own drives; it just can't share or download the crowd map.")
                }

                Section("Your data") {
                    if let t = model.totals {
                        LabeledContent("Drives", value: "\(t.trips)")
                        LabeledContent("Readings", value: "\(t.samples)")
                        LabeledContent("Spots mapped", value: "\(t.cells)")
                        LabeledContent("Waiting to upload", value: "\(t.pending)")
                    }
                    Button("Delete all drives and readings", role: .destructive) { confirmDelete = true }
                        .disabled(model.session.isActive)
                }

                Section {
                    Button {
                        model.session.startDemo(timeScale: 1)
                    } label: {
                        Label("Demo drive: Denver to Telluride", systemImage: "play.circle")
                    }
                    .disabled(model.session.isActive)
                    Button {
                        model.session.startDemo(timeScale: 10)
                    } label: {
                        Label("Demo drive at 10x speed", systemImage: "forward.circle")
                    }
                    .disabled(model.session.isActive)
                } header: {
                    Text("Try it")
                } footer: {
                    Text("A scripted drive with simulated dead zones, so you can see and hear the warnings while parked. Nothing from a demo is saved.")
                }

                Section("About") {
                    LabeledContent("Version", value: APIClient.versionLabel)
                    Text("Tip: say “Hey Siri, start Droppy” to begin a drive hands-free.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.background.ignoresSafeArea())
            .navigationTitle("Settings")
            .onChange(of: settings.carrier) { _, _ in model.carrierChanged() }
            .task { await model.refreshTotals() }
            .confirmationDialog("Delete all drives and readings on this phone?", isPresented: $confirmDelete,
                                titleVisibility: .visible) {
                Button("Delete everything", role: .destructive) { Task { await model.deleteAllData() } }
            } message: {
                Text("Readings already shared stay on the anonymous map.")
            }
        }
    }

    private func testServer() async {
        serverCheck = "Checking…"
        do {
            let ok = try await APIClient(baseURL: model.settings.serverURL).health()
            serverCheck = ok ? "Connected. The server is healthy." : "The server responded but isn't healthy."
        } catch {
            serverCheck = "Couldn't reach the server: \(error.localizedDescription)"
        }
    }
}
