import ActivityKit
import AppIntents
import Foundation

nonisolated struct HushrelayDictationActivityAttributes: ActivityAttributes {
    nonisolated enum Stage: String, Codable, Hashable, Sendable {
        case recording
        case transcribing
        case copied
    }

    nonisolated struct ContentState: Codable, Hashable, Sendable {
        var stage: Stage
        var startedAt: Date
        var subtitle: String
    }

    var sessionID: String
}

nonisolated enum HushrelaySystemCommand: String, Codable, Sendable {
    case toggleDictation
    case stopDictation
    case cancelDictation
    case warmSession
}

/// Bridges Live Activity and Control Center intents back into the main app's controller.
actor HushrelaySystemCommandBus {
    static let shared = HushrelaySystemCommandBus()

    private var handler: (@MainActor @Sendable (HushrelaySystemCommand) async -> String?)?

    func register(_ handler: @escaping @MainActor @Sendable (HushrelaySystemCommand) async -> String?) {
        self.handler = handler
    }

    @discardableResult
    func dispatch(_ command: HushrelaySystemCommand) async -> String? {
        guard let handler else { return nil }
        return await handler(command)
    }
}

nonisolated struct StopHushrelayDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Finish dictation"
    static let description = IntentDescription("Stops recording, transcribes on device and copies the text.")
    static let isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult {
        await HushrelaySystemCommandBus.shared.dispatch(.stopDictation)
        return .result()
    }
}

nonisolated struct CancelHushrelayDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Cancel dictation"
    static let description = IntentDescription("Discards the recording.")
    static let isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult {
        await HushrelaySystemCommandBus.shared.dispatch(.cancelDictation)
        return .result()
    }
}

/// The Dynamic Island and Lock Screen activity of a meeting being recorded on this iPhone.
nonisolated struct HushrelayMeetingActivityAttributes: ActivityAttributes {
    nonisolated enum Stage: String, Codable, Hashable, Sendable {
        case recording
        /// Paused by hand, or a call or another app has the microphone for now.
        case paused
        case summarizing
        case saved
        /// Saved; the summary is written next time Hushrelay is open.
        case summaryQueued
    }

    nonisolated struct ContentState: Codable, Hashable, Sendable {
        var stage: Stage
        /// What the timer counts up from: the start, moved later by every finished pause.
        var startedAt: Date
        /// How many moments were bookmarked: a count only, since the Lock Screen is visible to others.
        var moments = 0
        /// When the pause in force began, so the timer stands still at it.
        var pausedAt: Date?
        /// Labs › Pause meetings: the activity shows Pause and Resume.
        var canPause: Bool?
    }

    var sessionID: String
}

nonisolated enum HushrelayMeetingCommand: String, Codable, Sendable {
    case start
    case stop
    /// Start when idle, stop when recording: the Action Button and Control Center.
    case toggle
    case bookmark
    case pause
    case resume
    /// Pause when recording, resume when paused: Control Center.
    case togglePause
}

/// Bridges the meeting's Live Activity buttons, controls and shortcuts back into the main app's controller.
/// An intent can run before the controller has registered (Hushrelay was relaunched in the background
/// to run it), so a command that finds no handler waits here, and registering replays it.
actor HushrelayMeetingCommandBus {
    static let shared = HushrelayMeetingCommandBus()

    /// A command older than this belongs to a press nobody is waiting on any more.
    static let pendingLifetime: TimeInterval = 60

    private var handler: (@MainActor @Sendable (HushrelayMeetingCommand) async -> Void)?
    private var pending: [(command: HushrelayMeetingCommand, at: Date)] = []

    func register(_ handler: @escaping @MainActor @Sendable (HushrelayMeetingCommand) async -> Void) async {
        self.handler = handler
        let waiting = pending.filter { Date().timeIntervalSince($0.at) < Self.pendingLifetime }
        pending = []
        for entry in waiting { await handler(entry.command) }
    }

    func dispatch(_ command: HushrelayMeetingCommand) async {
        guard let handler else {
            pending.append((command, Date()))
            // Nothing can record or stop a meeting without the controller, but Stop must still
            // take its Live Activity down so the button never leaves a dead recording on screen.
            if command == .stop { await HushrelayMeetingActivityEnder.endAll() }
            return
        }
        await handler(command)
    }
}

/// Ends every meeting Live Activity: Stop's fallback when no recording is running in this process.
nonisolated enum HushrelayMeetingActivityEnder {
    static func endAll() async {
        for activity in Activity<HushrelayMeetingActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}

nonisolated struct StopHushrelayMeetingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop meeting"
    static let description = IntentDescription("Stops recording the meeting and writes its transcript on device.")

    init() {}

    func perform() async throws -> some IntentResult {
        await HushrelayMeetingCommandBus.shared.dispatch(.stop)
        return .result()
    }
}

/// Marks this moment of the meeting being recorded, so the summary covers it and the transcript shows it.
nonisolated struct BookmarkHushrelayMeetingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Bookmark meeting moment"
    static let description = IntentDescription("Marks this moment in the meeting being recorded on device.")

    init() {}

    func perform() async throws -> some IntentResult {
        await HushrelayMeetingCommandBus.shared.dispatch(.bookmark)
        return .result()
    }
}

/// Starts recording a meeting on this iPhone. `AudioRecordingIntent` lets it start the
/// microphone from the Action Button, Control Center or Siri without opening Hushrelay; the
/// meeting's Live Activity shows it is recording.
nonisolated struct StartHushrelayMeetingIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Record meeting"
    static let description = IntentDescription("Starts recording a meeting and transcribes it on device.")

    init() {}

    func perform() async throws -> some IntentResult {
        await HushrelayMeetingCommandBus.shared.dispatch(.start)
        return .result()
    }
}

/// Starts a meeting, or stops the one being recorded: one press for the Action Button or Control Center.
nonisolated struct ToggleHushrelayMeetingIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Record or stop meeting"
    static let description = IntentDescription("Starts recording a meeting, or stops the one being recorded, on device.")

    init() {}

    func perform() async throws -> some IntentResult {
        await HushrelayMeetingCommandBus.shared.dispatch(.toggle)
        return .result()
    }
}
