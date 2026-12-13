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
