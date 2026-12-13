import AppIntents
import Foundation

/// Action Button, Back Tap, Siri, and Shortcuts entry point.
/// Conforms to `AudioRecordingIntent` + `LiveActivityIntent` so iOS permits
/// starting or stopping background microphone dictation with a Live Activity.
nonisolated struct DictateWithHushrelayIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Dictate with Hushrelay"
    static let description = IntentDescription(
        "Press once to record, again to transcribe on device and copy the text."
    )

    init() {}

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let output = await HushrelaySystemCommandBus.shared.dispatch(.toggleDictation) ?? ""
        return .result(value: output)
    }
}

nonisolated struct WarmHushrelayKeyboardIntent: AppIntent {
    static let title: LocalizedStringResource = "Warm Hushrelay Keyboard"
    static let description = IntentDescription(
        "Lets the keyboard dictate without opening Hushrelay."
    )
    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = .foreground

    init() {}

    func perform() async throws -> some IntentResult {
        await HushrelaySystemCommandBus.shared.dispatch(.warmSession)
        return .result()
    }
}

nonisolated struct HushrelayShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: DictateWithHushrelayIntent(),
            phrases: [
                "Dictate with \(.applicationName)",
                "Start \(.applicationName) dictation",
            ],
            shortTitle: "Dictate",
            systemImageName: "mic.fill"
        )
        AppShortcut(
            intent: WarmHushrelayKeyboardIntent(),
            phrases: [
                "Warm \(.applicationName) keyboard",
                "Start \(.applicationName) session",
            ],
            shortTitle: "Warm keyboard",
            systemImageName: "keyboard"
        )
        AppShortcut(
            intent: ToggleHushrelayMeetingIntent(),
            phrases: [
                "Record a meeting with \(.applicationName)",
                "Start or stop a \(.applicationName) meeting",
            ],
            shortTitle: "Record meeting",
            systemImageName: "waveform.badge.mic"
        )
        AppShortcut(
            intent: BookmarkHushrelayMeetingIntent(),
            phrases: [
                "Bookmark this moment in \(.applicationName)",
                "Mark this in the \(.applicationName) meeting",
            ],
            shortTitle: "Bookmark moment",
            systemImageName: "bookmark"
        )
        AppShortcut(
            intent: StopHushrelayMeetingIntent(),
            phrases: [
                "Stop the \(.applicationName) meeting",
            ],
            shortTitle: "Stop meeting",
            systemImageName: "stop.fill"
        )
    }
}
