import SwiftUI
import UIKit

@main
struct HushrelayMobileApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var dictation = DictationController.shared
    @State private var openedFromKeyboard = Self.initialOpenedFromKeyboard
    @State private var showSetup = SettingsSnapshotFixture.showsSetupSheet
    @State private var openPage: SettingsPage?
    /// Counts the keyboard's Open Hushrelay taps from the Hushrelay key menu: each one shows Home.
    @State private var homeRequests = 0

    init() {
        TypingLogSettings().turnOffOnce()
        RetiredLabs.applyOnce()
        #if DEBUG
        FullKeyboardSettings().applyLaunchArguments()
        TypingLogSettings().applyLaunchArguments()
        HinglishSettings().applyLaunchArguments()
        GreeklishSettings().applyLaunchArguments()
        TwoLanguageDictationSettings().applyLaunchArguments()
        ShowWhatGoesInSettings().applyLaunchArguments()
        ParakeetLiveWordsSettings().applyLaunchArguments()
        VoiceIsolationSettings().applyLaunchArguments()
        WhileDictatingAudioSettings().applyLaunchArguments()
        MultilingualParakeetSettings().applyLaunchArguments()
        KeyboardParakeetSettings().applyLaunchArguments()
        CaramelTalkBackSettings().applyLaunchArguments()
        SettingsSnapshotFixture.applyDefaults()
        #endif
        KeyboardParakeetSettings().forgetUnavailableWithoutReason()
        HushrelayInbox.sweep()
        MeetingIntentFile.sweep()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            MeetingController.shared.recoverAtLaunch()
        }
    }

    private static var initialOpenedFromKeyboard: Bool {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "--snap-state"), idx + 1 < args.count else {
            return false
        }
        return args[idx + 1].hasPrefix("handoff-")
        #else
        return false
        #endif
    }

    #if DEBUG
    @ViewBuilder
    private var debugSnapshotView: some View {
        if let keyboardScene = KeyboardSnapshotStage.requestedScene {
            KeyboardSnapshotStage(scene: keyboardScene)
        } else if let fullKeyboardScene = FullKeyboardSnapshotStage.requestedScene {
            FullKeyboardSnapshotStage(scene: fullKeyboardScene)
        } else if let experimentsScene = ExperimentsSnapshotStage.requestedScene {
            ExperimentsSnapshotStage(scene: experimentsScene)
        } else if let hostedScene = HostedKeyboardConversationStage.requestedScene {
            HostedKeyboardConversationStage(scene: hostedScene, dictation: dictation)
        }
    }

    private static var hasDebugSnapshotScene: Bool {
        KeyboardSnapshotStage.requestedScene != nil
            || FullKeyboardSnapshotStage.requestedScene != nil
            || ExperimentsSnapshotStage.requestedScene != nil
            || HostedKeyboardConversationStage.requestedScene != nil
    }
    #endif

    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
                Color.clear
            } else {
                #if DEBUG
                if Self.hasDebugSnapshotScene {
                    debugSnapshotView
                } else {
                    mainWindowContent
                }
                #else
                mainWindowContent
                #endif
            }
        }
    }

    @ViewBuilder
    private var mainWindowContent: some View {
        #if HUSHRELAY_RESEARCH
        TypingLabView()
        #else
        ContentView(
            dictation: dictation,
            openedFromKeyboard: $openedFromKeyboard,
            showSetup: $showSetup,
            openPage: $openPage,
            homeRequests: homeRequests
        )
        .onOpenURL { url in
            // What's new waits for an open that no link asked for.
            WhatsNew.openedByLink = true
            // A Hushrelay words or meeting file from AirDrop, Files or Open in Hushrelay: its review sheet.
            if HushrelayInbox.open(url) { return }
            guard let request = KeyboardLaunchRequest(url: url) else { return }
            if case .setup = request {
                openedFromKeyboard = false
                showSetup = true
            } else if case .translationSettings = request {
                openedFromKeyboard = false
                openPage = .dictation
            } else if case .home = request {
                openedFromKeyboard = false
                showSetup = false
                homeRequests += 1
            } else if case .pasteSettings = request {
                openedFromKeyboard = false
                openPage = .keyboard
                if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(settingsURL)
                }
            } else {
                openedFromKeyboard = true
            }
            dictation.handleKeyboardLaunch(request)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .background {
                // The next open counts as plain again unless a link comes with it.
                WhatsNew.openedByLink = false
                openedFromKeyboard = false
                dictation.appMovedToBackground()
            } else if phase == .active {
                dictation.endStaleLiveActivities()
                dictation.appBecameActive()
                // Settings › Dictation › Speech model in keyboard: picks its download up.
                dictation.startKeyboardParakeetDownloadIfWanted()
                // Settings › Labs › 14-language speech model: downloads on Wi-Fi when opted in.
                CohereNanoDownload.shared.startAutomaticallyIfNeeded()
                // A meeting stopped from the Lock Screen: its summary is written now Hushrelay is open.
                Task { await MeetingController.shared.summarizeQueued() }
                // Labs › Import audio and video: files shared to Hushrelay or left by a shortcut.
                MeetingMediaImporter.shared.appBecameActive()
            }
        }
        #endif
    }
}
