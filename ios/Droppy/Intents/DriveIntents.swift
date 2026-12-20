import AppIntents

/// "Hey Siri, start Droppy": hands-free start from the car.
struct StartDriveIntent: AppIntent {
    static var title: LocalizedStringResource = "Start a Drive"
    static var description = IntentDescription("Starts logging coverage and warning about dead zones ahead.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        if !model.session.isActive {
            await model.startDrive(destination: nil)
        }
        return .result(dialog: "Droppy is watching the road ahead.")
    }
}

struct StopDriveIntent: AppIntent {
    static var title: LocalizedStringResource = "Stop the Drive"
    static var description = IntentDescription("Stops the current Droppy drive.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        guard model.session.isActive else { return .result(dialog: "No drive is running.") }
        await model.stopDrive()
        return .result(dialog: "Drive stopped.")
    }
}

struct DroppyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartDriveIntent(),
            phrases: ["Start \(.applicationName)", "Start a drive with \(.applicationName)", "Start a \(.applicationName) drive"],
            shortTitle: "Start Drive",
            systemImageName: "car.fill"
        )
        AppShortcut(
            intent: StopDriveIntent(),
            phrases: ["Stop \(.applicationName)", "Stop my \(.applicationName) drive"],
            shortTitle: "Stop Drive",
            systemImageName: "stop.circle"
        )
    }
}
