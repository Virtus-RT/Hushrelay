import Foundation

/// Whether the keyboard dictates by itself, in its own process with Hushrelay closed (iOS 26,
/// `KeyboardLocalDictation`), so Hushrelay needn't keep the mic warm for it: there Keep mic warm
/// defaults to Off and its row hides (`KeyboardBridge.warmDuration`). Not before iOS 26, and
/// not while the keyboard can't dictate by itself: it couldn't get its speech model
/// (`LanguageSettings.keyboardNeedsHushrelay`), or Hushrelay was opened for a dictation in the last
/// `recentWindow` (recorded by the keyboard, and by Hushrelay whatever the reason), until the
/// keyboard next finishes a dictation by itself. Which speech model is picked never stops it:
/// the keyboard dictates the multilingual model's languages too, with Apple's speech
/// recognition until it has that model loaded.
nonisolated struct KeyboardSelfDictation {
    enum Reason: String {
        case memory
        case speechModel
        /// Hushrelay found Apple has no speech model for the language on this iPhone.
        case languageUnavailable
        /// The keyboard's WebKit page has no microphone or no audio at all
        /// (`KeyboardCaptureAvailability`): iOS Lockdown Mode turns `getUserMedia` and Web Audio
        /// off, so nothing the keyboard does can record. Dictation in Hushrelay still works.
        case webCapture
        /// Hushrelay saw the keyboard open it for a dictation, whatever the keyboard's reason.
        case openedHushrelay
    }

    static let handedToHushrelayKey = "keyboard.handedDictationToHushrelay"
    static let handedToHushrelayAtKey = "keyboard.handedDictationToHushrelayAt"
    /// How long one dictation the keyboard handed to Hushrelay keeps the warm mic's default, unless
    /// the keyboard dictates by itself sooner: a week, as memory runs short with how the iPhone
    /// is used (older 4 GB models, many apps open), which comes back from one day to the next.
    static let recentWindow: TimeInterval = 7 * 24 * 60 * 60
    static let firstVersion = 26

    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = KeyboardBridge.sharedDefaults) {
        self.defaults = defaults
    }

    /// Written by the keyboard as it opens Hushrelay because it can't dictate by itself: Open Hushrelay in
    /// the line that says why, or before iOS 26 Dictate itself.
    func recordHandedToHushrelay(_ reason: Reason, at now: Date = Date()) {
        defaults?.set(reason.rawValue, forKey: Self.handedToHushrelayKey)
        defaults?.set(now.timeIntervalSince1970, forKey: Self.handedToHushrelayAtKey)
    }

    /// Written by Hushrelay as the keyboard opens it for a dictation, for any reason (one the keyboard
    /// didn't record, such as a dictation it couldn't start), keeping the keyboard's reason.
    func recordOpenedHushrelay(at now: Date = Date()) {
        recordHandedToHushrelay(handedToHushrelay?.reason ?? .openedHushrelay, at: now)
    }

    /// The keyboard finished a dictation by itself again.
    func clearHandedToHushrelay() {
        guard defaults?.object(forKey: Self.handedToHushrelayKey) != nil else { return }
        defaults?.removeObject(forKey: Self.handedToHushrelayKey)
        defaults?.removeObject(forKey: Self.handedToHushrelayAtKey)
    }

    var handedToHushrelay: (reason: Reason, at: Date)? {
        guard let raw = defaults?.string(forKey: Self.handedToHushrelayKey), let reason = Reason(rawValue: raw),
              let at = defaults?.object(forKey: Self.handedToHushrelayAtKey) as? Double else { return nil }
        return (reason, Date(timeIntervalSince1970: at))
    }

    /// Why the keyboard can't dictate in its own process, or nil when it dictates by itself.
    /// From iOS 26, with `includeRecentHandoff` false (the keyboard's own question), only
    /// `speechModel`, `languageUnavailable` or `memory`.
    func handoffReason(
        osMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
        now: Date = Date(),
        hasMemoryToStart: Bool = true,
        includeRecentHandoff: Bool = true
    ) -> Reason? {
        guard osMajorVersion >= Self.firstVersion else { return .openedHushrelay }
        if includeRecentHandoff,
           let handed = handedToHushrelay,
           now.timeIntervalSince(handed.at) < Self.recentWindow {
            return handed.reason
        }
        // Before the speech model and memory: without WebKit's microphone no model helps, and the
        // tap can say so with Open Hushrelay instead of failing through the capture.
        if KeyboardCaptureAvailability(defaults: defaults).isUnavailable { return .webCapture }
        let languages = LanguageSettings(defaults: defaults)
        if languages.keyboardNeedsHushrelay(now: now) {
            return languages.keyboardLanguageUnavailable ? .languageUnavailable : .speechModel
        }
        if !hasMemoryToStart || Self.simulatesShortMemory(defaults) {
            return .memory
        }
        return nil
    }

    /// Simulator builds only: the App Group's `simulator.keyboardMemoryShort` stands in for an
    /// iPhone short of keyboard memory, which a simulator never is, for screenshots and recordings.
    static func simulatesShortMemory(_ defaults: UserDefaults?) -> Bool {
        #if targetEnvironment(simulator)
        defaults?.bool(forKey: "simulator.keyboardMemoryShort") == true
        #else
        false
        #endif
    }

    func dictatesItself(
        osMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
        now: Date = Date()
    ) -> Bool {
        handoffReason(osMajorVersion: osMajorVersion, now: now) == nil
    }
}
