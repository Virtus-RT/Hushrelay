import AppIntents
import Foundation

/// Shared between HushrelayMobile and HushrelayWidgets so Control Center, Lock Screen, and Action Button
/// controls can start or finish dictation in Hushrelay.
@available(iOS 18.0, *)
nonisolated struct ToggleHushrelayControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Dictate with Hushrelay"
    static let description = IntentDescription("Starts or finishes on-device dictation and copies the text.")
    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = .foreground
    static let isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult {
        await HushrelaySystemCommandBus.shared.dispatch(.toggleDictation)
        return .result()
    }
}
