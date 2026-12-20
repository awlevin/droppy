import AVFoundation
import DroppyCore
import Foundation
import UIKit
import UserNotifications

/// Delivers drive alerts three ways: a time-sensitive notification (breaks
/// through Driving Focus if allowed), a spoken voice prompt, and a haptic tap.
@MainActor
final class AlertService: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private(set) var notificationsAllowed = false

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func refreshAuthorization() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationsAllowed = settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        let granted = (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        notificationsAllowed = granted
        return granted
    }

    func deliver(_ alert: DriveAlert, units: UnitSystem, speak: Bool) {
        let text = Phrasing.text(for: alert, units: units)

        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        content.sound = speak ? nil : .default // the voice is the sound
        content.interruptionLevel = .timeSensitive
        content.threadIdentifier = "drive"
        let id: String
        switch alert {
        case .deadZoneAhead(let w): id = "zone-\(w.zoneID)-\(Int(w.lead))"
        case .backOnline: id = "back-\(Int(Date().timeIntervalSince1970))"
        }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))

        if speak { say(text.spoken) }
        if UIApplication.shared.applicationState == .active {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }

    func say(_ sentence: String) {
        let session = AVAudioSession.sharedInstance()
        // Voice-prompt mode is what navigation apps use: it ducks music, plays
        // alongside podcasts, and can be heard during a phone call.
        try? session.setCategory(.playback, mode: .voicePrompt,
                                 options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
        let utterance = AVSpeechUtterance(string: sentence)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.prefersAssistiveTechnologySettings = true
        synthesizer.speak(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard !self.synthesizer.isSpeaking else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
