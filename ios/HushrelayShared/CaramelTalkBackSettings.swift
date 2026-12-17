import Foundation

/// Labs › Talk back with Caramel-2: an opt-in on-device voice that answers after
/// dictation (and can say anything typed in its card). Off by default. Stored in
/// the App Group so the keyboard extension's shared settings see the same switch.
nonisolated struct CaramelTalkBackSettings {
    static let enabledKey = "experiments.caramelTalkBack"
    static let voiceKey = "experiments.caramelTalkBack.voice"
    static let toneKey = "experiments.caramelTalkBack.tone"
    static let launchArgument = "--experiment-caramel-talk-back"

    static let defaultVoice = "caramel-2-female"
    static let defaultTone = "normal"

    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = KeyboardBridge.sharedDefaults) {
        self.defaults = defaults
    }

    /// Opt-in Labs switch — always `false` until turned on by the user.
    var isEnabled: Bool {
        get { defaults?.bool(forKey: Self.enabledKey) ?? false }
        nonmutating set { defaults?.set(newValue, forKey: Self.enabledKey) }
    }

    var voice: String {
        get { defaults?.string(forKey: Self.voiceKey) ?? Self.defaultVoice }
        nonmutating set { defaults?.set(newValue, forKey: Self.voiceKey) }
    }

    var tone: String {
        get { defaults?.string(forKey: Self.toneKey) ?? Self.defaultTone }
        nonmutating set { defaults?.set(newValue, forKey: Self.toneKey) }
    }

    /// Simulator scenes and UI tests pass `--experiment-caramel-talk-back` to turn it on.
    func applyLaunchArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) {
        if arguments.contains(Self.launchArgument) {
            isEnabled = true
        }
    }
}
