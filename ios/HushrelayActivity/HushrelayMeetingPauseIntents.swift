import AppIntents
import Foundation

/// Pauses the meeting being recorded: the microphone stops and nothing is heard until Resume.
nonisolated struct PauseHushrelayMeetingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Pause meeting"
    static let description = IntentDescription("Stops the microphone until you resume. The meeting's time doesn't count the pause.")

    init() {}

    func perform() async throws -> some IntentResult {
        await HushrelayMeetingCommandBus.shared.dispatch(.pause)
        return .result()
    }
}

/// Starts the microphone again for a paused meeting. `AudioRecordingIntent`, as Record is, so it can
/// do so from the Lock Screen without opening Hushrelay.
nonisolated struct ResumeHushrelayMeetingIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Resume meeting"
    static let description = IntentDescription("Starts recording the paused meeting again, on device.")

    init() {}

    func perform() async throws -> some IntentResult {
        await HushrelayMeetingCommandBus.shared.dispatch(.resume)
        return .result()
    }
}

/// Pauses the meeting being recorded, or resumes the paused one: one press for Control Center.
nonisolated struct ToggleHushrelayMeetingPauseIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Pause or resume meeting"
    static let description = IntentDescription("Pauses the meeting being recorded, or resumes the paused one, on device.")

    init() {}

    func perform() async throws -> some IntentResult {
        await HushrelayMeetingCommandBus.shared.dispatch(.togglePause)
        return .result()
    }
}
