import StoreKit
import SwiftUI
import UIKit

private struct AppRecordingClockLabel: View {
    let dictation: DictationController

    var body: some View {
        Text(HushrelayTheme.formatClock(TimeInterval(dictation.recordingWholeSeconds)))
            .font(.subheadline.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(HushrelayTheme.textBase)
    }
}

private struct AppWarmRemainingLabel: View {
    let dictation: DictationController

    var body: some View {
        Text(dictation.keyboardSessionDisplayRemaining)
            .font(.subheadline.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(HushrelayTheme.textMuted)
    }
}

struct ContentView: View {
    private enum AppStageMode: Equatable {
        case idle
        case recording
        case transcribing
        case preparing
        case permission
        case failed
    }

    @Environment(\.openURL) private var openURL
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Bindable var dictation: DictationController
    @State private var chat = VoiceChat()
    @State private var talkBack = CaramelTalkBackController.shared
    @Binding var openedFromKeyboard: Bool
    @Binding var showSetup: Bool
    /// A settings page the keyboard asked for (`KeyboardLaunchRequest.translationSettings`).
    var openPage: Binding<SettingsPage?> = .constant(nil)
    /// Goes up by one at each Open Hushrelay from the keyboard's Hushrelay key menu
    /// (`KeyboardLaunchRequest.home`): Settings closes back to Home.
    var homeRequests = 0
    @State private var setupMonitor = KeyboardSetupMonitor()
    @State private var keyboardSpeech = KeyboardSpeechPreparation()
    @State private var onboardingPage = OnboardingProgress.launchPage
    @State private var settingsPath = SettingsSnapshotFixture.initialPath
    /// Settings › Dictation opened from the speech model card: it starts at that card's row.
    @State private var dictationOpensAtSpeechModel = false
    @State private var showAcknowledgements = false
    /// What's new, open over Home: once after an update (WhatsNew), or from its row.
    @State private var whatsNew: WhatsNewRelease?
    /// Whether Hushrelay went to the background, so only a real return starts the keyboard's check over.
    @State private var keyboardCheckWasInBackground = false

    @ScaledMetric(relativeTo: .title3) private var headerMarkSize: CGFloat = 22
    @ScaledMetric(relativeTo: .body) private var stageWellHeight: CGFloat = 52
    @ScaledMetric(relativeTo: .body) private var stageControlHeight: CGFloat = 40
    private static let stageInset: CGFloat = 6
    @ScaledMetric(relativeTo: .body) private var stageCancelWidth: CGFloat = 40
    @ScaledMetric(relativeTo: .body) private var stageDoneWidth: CGFloat = 78
    @ScaledMetric(relativeTo: .body) private var stageIdleWidth: CGFloat = 108
    @ScaledMetric(relativeTo: .body) private var stageSetupWidth: CGFloat = 102

    private static var simulatesHomeButtonDevice: Bool {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "--snap-state"), idx + 1 < args.count else { return false }
        return args[idx + 1] == "handoff-no-home-bar"
    }

    var body: some View {
        ZStack {
            HushrelayTheme.bgDeep
                .ignoresSafeArea()

            if openedFromKeyboard {
                keyboardHandoffView
                    .transition(.opacity)
            } else if onboardingPage != nil {
                OnboardingView(dictation: dictation, monitor: setupMonitor, keyboardSpeech: keyboardSpeech, page: $onboardingPage)
                    .transition(.opacity)
            } else {
                standaloneView
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .background {
            // Translate what I say's session before iOS 26 (TranslationSessionHost).
            if #available(iOS 26.0, *) {
                EmptyView()
            } else {
                TranslationSessionHostView()
            }
        }
        .task { keyboardSpeech.start { dictation.engine } }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                keyboardCheckWasInBackground = true
            case .active:
                // Only after a real background trip: an alert, Face ID or Control Center goes
                // inactive and back without suspending anything, and launch starts active. The
                // app's own preparation resumes in HushrelayMobileApp, which tracks it the same way.
                if keyboardCheckWasInBackground {
                    keyboardCheckWasInBackground = false
                    keyboardSpeech.resumeOnForeground { dictation.engine }
                }
                // Opened from a keyboard handing its dictations to Hushrelay: check again whether it must.
                keyboardSpeech.recheckKeyboardHandoff { dictation.engine }
            default:
                break
            }
        }
        .animation(HushrelayMotion.reducedFade, value: openedFromKeyboard)
        .animation(HushrelayMotion.reducedFade, value: onboardingPage == nil)
    }

    private var appStageMode: AppStageMode {
        switch dictation.phase {
        case .recording:
            .recording
        case .transcribing:
            .transcribing
        case .preparingModel:
            .preparing
        case .requestingPermission:
            .permission
        case .failed:
            .failed
        case .modelRequired, .ready:
            .idle
        }
    }

    private var handoffScopePhase: DotScopePhase {
        switch dictation.phase {
        case .recording:
            .recording
        case .transcribing:
            .processing
        default:
            .hidden
        }
    }

    private var stageScopePhase: DotScopePhase {
        switch dictation.phase {
        case .recording:
            .recording
        case .transcribing:
            .processing
        case .preparingModel, .requestingPermission:
            .hidden
        case .failed:
            .failed
        case .modelRequired, .ready:
            .idle
        }
    }

    private var setupStepsLeft: Int {
        // The Hushrelay key's own model counts: Ready means dictation works in other apps.
        setupMonitor.stepsLeft(modelReady: dictation.isModelReady && keyboardSpeech.isReady)
    }

    private var hasTranscript: Bool {
        !dictation.transcript.isEmpty
    }

    // MARK: - Standalone App

    private var standaloneView: some View {
        NavigationStack(path: $settingsPath) {
            homeView
                .navigationTitle("Hushrelay")
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: SettingsPage.self) { page in
                    settingsPage(page)
                }
        }
        .onChange(of: openPage.wrappedValue, initial: true) { _, page in
            guard let page else { return }
            settingsPath = [page]
            openPage.wrappedValue = nil
        }
        .onChange(of: homeRequests) { _, _ in
            settingsPath = []
        }
        .tint(HushrelayTheme.textBase)
        .sheet(isPresented: $showSetup) {
            SetupSheet(dictation: dictation, monitor: setupMonitor, keyboardSpeech: keyboardSpeech)
        }
        .sheet(item: $whatsNew) { release in
            WhatsNewSheet(release: release)
        }
        // A moment after Home comes to the front, so a link that opened Hushrelay (the keyboard, a
        // words file) has arrived first; then only over Home itself, with nothing being dictated.
        .task(id: scenePhase) {
            guard scenePhase == .active, WhatsNew.dueAtLaunch != nil, !WhatsNew.shownThisLaunch else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let release = WhatsNew.shows(WhatsNew.dueAtLaunch, at: whatsNewMoment) else { return }
            showWhatsNew(release)
        }
        // Gently invoke Apple's native StoreKit review sheet only in the container app,
        // after setup is complete and >= 10 successful dictations, yielding to What's new.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            let version = ReviewPrompt.currentAppVersion
            guard ReviewPrompt.shouldPrompt(
                dictationCount: dictation.keyboardBridge.successfulDictationCount,
                currentVersion: version,
                at: reviewPromptMoment
            ) else { return }
            ReviewPrompt.recordPrompted(version: version)
            requestReview()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                setupMonitor.refresh()
            }
        }
        // While Home or its setup sheet shows, once a second: what changes with Hushrelay still in
        // front (the keyboard's Allow Paste flag, keyboards added from Settings beside it in
        // Split View) has no notification of its own.
        .task(id: setupIsShowing) {
            while setupIsShowing, !Task.isCancelled {
                setupMonitor.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: settingsPath) { _, path in
            if path.isEmpty { dictationOpensAtSpeechModel = false }
        }
    }

    private var whatsNewMoment: WhatsNewMoment {
        let busy: Set<AppStageMode> = [.recording, .transcribing, .permission]
        return WhatsNewMoment(
            openedByLink: WhatsNew.openedByLink,
            shownThisLaunch: WhatsNew.shownThisLaunch,
            setupSheet: showSetup,
            settingsPage: !settingsPath.isEmpty,
            presenting: whatsNew != nil || WhatsNew.somethingIsPresented,
            dictationBusy: chat.active || busy.contains(appStageMode),
            active: scenePhase == .active
        )
    }

    private var reviewPromptMoment: ReviewPromptMoment {
        let busy: Set<AppStageMode> = [.recording, .transcribing, .preparing, .permission]
        return ReviewPromptMoment(
            openedByLink: WhatsNew.openedByLink,
            setupComplete: onboardingPage == nil && setupStepsLeft == 0,
            setupSheet: showSetup,
            settingsPage: !settingsPath.isEmpty,
            presenting: whatsNew != nil || showAcknowledgements || WhatsNew.somethingIsPresented,
            dictationBusy: chat.active || busy.contains(appStageMode),
            active: scenePhase == .active,
            isSnapshot: OnboardingFixture.isSnapshot && !ReviewPrompt.snapshotShows
        )
    }

    /// Marked seen as it shows, from the launch or the row.
    private func showWhatsNew(_ release: WhatsNewRelease) {
        WhatsNew.shownThisLaunch = true
        if !OnboardingFixture.isSnapshot { WhatsNew.markSeen(release) }
        whatsNew = release
    }

    private var setupIsShowing: Bool {
        scenePhase == .active && (settingsPath.isEmpty || showSetup)
    }

    /// Fits one screen: the header (with its status), Dictate, and the four pages. A wide
    /// window puts dictation on the left and the pages on the right.
    private var homeView: some View {
        ScrollView {
            Group {
                if sizeClass == .regular {
                    HStack(alignment: .top, spacing: HushrelayTheme.pageMargin) {
                        homeDictationColumn
                            .frame(maxWidth: .infinity, alignment: .leading)
                        homeLinksColumn
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        homeDictationColumn
                        homeLinksColumn
                            .padding(.top, 8)
                    }
                    .frame(maxWidth: HushrelayLayout.compactColumn)
                }
            }
            .padding(.horizontal, HushrelayTheme.pageMargin)
            .padding(.top, 14)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
            .animation(HushrelayMotion.stageAnimation(reduceMotion: reduceMotion), value: appStageMode)
            .animation(HushrelayMotion.settleAnimation(reduceMotion: reduceMotion), value: dictation.keyboardSessionEnabled)
            .animation(HushrelayMotion.settleAnimation(reduceMotion: reduceMotion), value: hasTranscript)
            .animation(HushrelayMotion.settleAnimation(reduceMotion: reduceMotion), value: setupStepsLeft)
            .animation(HushrelayMotion.settleAnimation(reduceMotion: reduceMotion), value: setupMonitor.needsAllowPasteSetting)
            .animation(HushrelayMotion.settleAnimation(reduceMotion: reduceMotion), value: talkBack.isEnabled)
            .animation(HushrelayMotion.settleAnimation(reduceMotion: reduceMotion), value: talkBack.replyText)
        }
        .onChange(of: dictation.completedHomeDictations) { _, _ in
            guard scenePhase == .active, !openedFromKeyboard, settingsPath.isEmpty else { return }
            chat.completed(dictation, talkBack)
        }
        .onChange(of: appStageMode) { _, mode in
            if mode == .recording { talkBack.stop() }
        }
        .onChange(of: talkBack.state) { old, _ in chat.voiceChanged(from: old, dictation, talkBack) }
        .onChange(of: talkBack.isEnabled) { _, enabled in
            if !enabled { chat.end(dictation, talkBack) }
        }
        .onChange(of: showSetup) { _, showing in
            if showing { chat.end(dictation, talkBack) }
        }
        .onChange(of: settingsPath) { _, path in
            if !path.isEmpty { chat.end(dictation, talkBack) }
        }
        .onDisappear {
            chat.end(dictation, talkBack)
            talkBack.stop()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                chat.end(dictation, talkBack)
                talkBack.stop()
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .defaultScrollAnchor(SettingsSnapshotFixture.scrollsToEnd ? .bottom : .top)
        .background(HushrelayTheme.bgDeep.ignoresSafeArea())
    }

    /// Home's dictation column: the header and its status, Dictate, then the transcript,
    /// notices and the speech model's cards.
    private var homeDictationColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerRow

            stageBar
                .disabled(chat.active && chat.phase != .listening)

            if talkBack.isEnabled {
                CaramelTalkBackCard(controller: talkBack, chat: chat, dictation: dictation)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }

            if hasTranscript {
                transcriptCard
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }

            if case .failed(let message) = dictation.phase {
                // Beside Use English, without "Try English.", which the button says.
                errorBanner(
                    dictation.languageOffer == nil ? message : dictation.languageOfferLine ?? message,
                    offer: dictation.languageOffer
                )
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else if let notice = dictation.languageNotice {
                noticeBanner(notice)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }

            // Settings › Dictation › Model: Multilingual: its download or load, beside dictation.
            MultilingualModelStatus(
                download: dictation.multilingualDownload,
                retry: { dictation.retryMultilingualParakeet() },
                turnOff: { dictation.turnOffMultilingualParakeet() },
                useMobileData: { dictation.useMobileDataForMultilingualParakeet() }
            )

            SpeechModelHomeCard(download: KeyboardParakeetDownload.shared, open: {
                dictationOpensAtSpeechModel = true
                settingsPath = [.dictation]
            })

            if setupMonitor.needsAllowPasteSetting {
                AllowPasteBanner(
                    openSettings: {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    },
                    dismiss: { setupMonitor.dismissAllowPasteSetting() }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
    }

    /// A wide window's other column: the four pages and the links below them.
    private var homeLinksColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard {
                ForEach(Array(SettingsPage.allCases.enumerated()), id: \.element) { index, page in
                    if index > 0 {
                        SettingsDivider(leading: 50)
                    }
                    NavigationLink(value: page) {
                        SettingsLinkLabel(title: page.title, icon: page.icon)
                    }
                    .buttonStyle(.plain)
                }
            }

            SettingsCard {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                } label: {
                    SettingsLinkLabel(title: String(localized: "iOS Settings"), icon: "gearshape", trailingIcon: "arrow.up.right")
                }
                .buttonStyle(.plain)

                SettingsDivider(leading: 50)

                Button {
                    OnboardingProgress.save(.setup)
                    onboardingPage = .setup
                } label: {
                    SettingsLinkLabel(title: String(localized: "Run setup again"), icon: "arrow.counterclockwise")
                }
                .buttonStyle(.plain)

                if let release = WhatsNew.current {
                    SettingsDivider(leading: 50)

                    Button {
                        showWhatsNew(release)
                    } label: {
                        SettingsLinkLabel(title: String(localized: "What's new"), icon: "newspaper")
                    }
                    .buttonStyle(.plain)
                }
            }

            // The privacy policy link App Review 5.1.1(i) asks for, with support and the
            // licence notices.
            SettingsCard {
                Button {
                    SafariSheet.present(HushrelayLinks.privacyPolicy)
                } label: {
                    SettingsLinkLabel(title: String(localized: "Privacy policy"), icon: "hand.raised", trailingIcon: "arrow.up.right")
                }
                .buttonStyle(.plain)

                SettingsDivider(leading: 50)

                Button {
                    SafariSheet.present(HushrelayLinks.support)
                } label: {
                    SettingsLinkLabel(title: String(localized: "Support"), icon: "questionmark.circle", trailingIcon: "arrow.up.right")
                }
                .buttonStyle(.plain)

                // Absent in a build without a report key (FeedbackRow).
                FeedbackRow(screen: "Home", dictation: dictation, divider: true)

                SettingsDivider(leading: 50)

                Button {
                    openURL(HushrelayLinks.appStoreReview)
                } label: {
                    SettingsLinkLabel(title: String(localized: "Rate Hushrelay on the App Store"), icon: "star", trailingIcon: "arrow.up.right")
                }
                .buttonStyle(.plain)

                SettingsDivider(leading: 50)

                // Desktop Hushrelay, beside the App Store row, so iPhone users find the Mac,
                // Windows and Linux app and its Meetings.
                Button {
                    openURL(HushrelayLinks.site)
                } label: {
                    SettingsLinkLabel(title: String(localized: "Hushrelay for Mac, Windows & Linux"), icon: "desktopcomputer", trailingIcon: "arrow.up.right")
                }
                .buttonStyle(.plain)

                SettingsDivider(leading: 50)

                Button {
                    showAcknowledgements = true
                } label: {
                    SettingsLinkLabel(title: String(localized: "Acknowledgements"), icon: "doc.text")
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $showAcknowledgements) {
                    AcknowledgementsView()
                }
            }
        }
    }

    @ViewBuilder
    private func settingsPage(_ page: SettingsPage) -> some View {
        switch page {
        case .dictation:
            DictationSettingsPage(dictation: dictation, opensAtSpeechModel: dictationOpensAtSpeechModel)
        case .keyboard:
            KeyboardSettingsPage(
                fullAccessOn: setupMonitor.fullAccessOn,
                needsAllowPasteSetting: setupMonitor.needsAllowPasteSetting,
                onDismissAllowPasteSetting: { setupMonitor.dismissAllowPasteSetting() }
            )
        case .privacy:
            PrivacySettingsPage()
        case .meetings:
            MeetingsPage(controller: MeetingController.shared)
        case .experiments:
            ExperimentsSettingsPage()
        }
    }

    private var headerRow: some View {
        let showRecordingPill = appStageMode == .recording
        let showWarmPill = appStageMode != .recording
            && appStageMode != .transcribing
            && dictation.keyboardSessionEnabled
        let showSetupStatus = !showRecordingPill && !showWarmPill

        return HStack(alignment: .center, spacing: 9) {
            HushrelayMarkView(
                size: headerMarkSize,
                color: showRecordingPill ? HushrelayTheme.warmPearl : HushrelayTheme.textBase
            )

            Text("Hushrelay")
                .font(.title3.weight(.semibold))
                .tracking(-0.2)
                .foregroundStyle(HushrelayTheme.textBase)

            Spacer()

            ZStack(alignment: .trailing) {
                SetupStatusRow(status: setupMonitor.status(dictation: dictation, keyboardSpeech: keyboardSpeech)) {
                    showSetup = true
                }
                .hushrelayTrayReveal(showSetupStatus, reduceMotion: reduceMotion, offsetY: 2)

                HStack(spacing: 6) {
                    HushrelayStatusDot(color: HushrelayTheme.danger, size: 6.5)
                    AppRecordingClockLabel(dictation: dictation)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(minHeight: 28)
                .background(Color.white.opacity(0.07), in: Capsule())
                .hushrelayTrayReveal(showRecordingPill, reduceMotion: reduceMotion, offsetY: 2)

                Button {
                    withAnimation(HushrelayMotion.settleAnimation(reduceMotion: reduceMotion)) {
                        dictation.turnOffWarmSession()
                    }
                } label: {
                    HStack(spacing: 6) {
                        HushrelayStatusDot(color: HushrelayTheme.warmMic, size: 6)
                        AppWarmRemainingLabel(dictation: dictation)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(minHeight: 28)
                    .background(Color.white.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Turn off warm mic")
                .hushrelayTrayReveal(showWarmPill, reduceMotion: reduceMotion, offsetY: 2)
            }
        }
        .frame(minHeight: 32)
    }

    private var stageBar: some View {
        let mode = appStageMode
        let showScope = stageScopePhase != .hidden
        let showRecordingControls = mode == .recording
        let showIdleTrigger = mode == .idle || mode == .failed
        let showPreparing = mode == .preparing
        let showPermission = mode == .permission
        let idleWidth: CGFloat = (dictation.phase == .modelRequired || mode == .failed) ? stageSetupWidth : stageIdleWidth

        let leadInset: Float = showRecordingControls
            ? Float(Self.stageInset + stageCancelWidth + 6)
            : 0.0
        let trailInset: Float = if showRecordingControls {
            Float(Self.stageInset + stageDoneWidth + 6)
        } else if showIdleTrigger {
            Float(Self.stageInset + idleWidth + 6)
        } else {
            0.0
        }

        return ZStack {
            HushrelayRecessedWell(isDark: true)

            // Permanently mounted so phosphor trails and inset springs never reset mid-session.
            DotScopeView(
                phase: stageScopePhase,
                tuning: .bar(leadingInset: leadInset, trailingInset: trailInset, fade: 28.0, spacing: 3.5),
                drawPlate: false,
                loudnessProvider: { [weak dictation] in dictation?.loudnessDB ?? -120.0 }
            )
            .clipShape(Capsule())
            .opacity(showScope ? 1.0 : 0.0)
            .allowsHitTesting(false)

            HStack(spacing: 10) {
                Button {
                    withAnimation(HushrelayMotion.stageAnimation(reduceMotion: reduceMotion)) {
                        dictation.cancelCurrentJob()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(HushrelayTheme.textMuted)
                        .frame(width: stageCancelWidth, height: stageControlHeight)
                        .background(Color.white.opacity(0.085), in: Circle())
                        .frame(minWidth: 44, minHeight: stageWellHeight, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel")
                .hushrelayControlReveal(
                    showRecordingControls,
                    reduceMotion: reduceMotion,
                    scale: 0.90,
                    blur: 2.5,
                    anchor: .leading
                )

                Spacer(minLength: 0)

                Button {
                    withAnimation(HushrelayMotion.stageAnimation(reduceMotion: reduceMotion)) {
                        dictation.finishRecording()
                    }
                } label: {
                    Text("Done")
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .foregroundStyle(HushrelayTheme.textBase)
                        .frame(width: stageDoneWidth, height: stageControlHeight)
                        .background(Color.white.opacity(0.15), in: Capsule())
                        .frame(minHeight: stageWellHeight, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hushrelayControlReveal(
                    showRecordingControls,
                    reduceMotion: reduceMotion,
                    scale: 0.90,
                    blur: 2.5,
                    anchor: .trailing
                )
            }
            .padding(.horizontal, Self.stageInset)

            HStack(spacing: 12) {
                Text(dictation.modelPreparation.detail)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(HushrelayTheme.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .layoutPriority(1)
                ProgressView(value: dictation.modelPreparation.fractionCompleted)
                    .tint(HushrelayTheme.textBase)
            }
            .padding(.horizontal, 18)
            .hushrelayControlReveal(showPreparing, reduceMotion: reduceMotion, scale: 0.96, blur: 2.0)

            Text("Allow microphone access…")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(HushrelayTheme.textMuted)
                .hushrelayControlReveal(showPermission, reduceMotion: reduceMotion, scale: 0.96, blur: 2.0)

            Button {
                withAnimation(HushrelayMotion.stageAnimation(reduceMotion: reduceMotion)) {
                    dictation.performPrimaryAction()
                }
            } label: {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    HStack(spacing: 6) {
                        Image(systemName: primaryActionIcon)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(HushrelayTheme.textMuted)
                        Text(primaryActionLabel)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .foregroundStyle(HushrelayTheme.textBase)
                    }
                    .padding(.horizontal, 12)
                    .frame(minWidth: idleWidth)
                    .frame(height: stageControlHeight)
                    .background(Color.white.opacity(0.09), in: Capsule())
                }
                .padding(.horizontal, Self.stageInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .hushrelayControlReveal(
                showIdleTrigger,
                reduceMotion: reduceMotion,
                scale: 0.92,
                blur: 2.5,
                anchor: .trailing
            )
        }
        .frame(height: stageWellHeight)
        .clipShape(Capsule())
    }

    private var transcriptCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(dictation.transcript)
                .font(.body)
                .lineSpacing(3)
                .foregroundStyle(HushrelayTheme.textBase)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Spacer()

                Button(dictation.copied ? String(localized: "Copied") : String(localized: "Copy")) {
                    dictation.copyTranscript()
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(dictation.copied ? HushrelayTheme.success : HushrelayTheme.textBase)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(minHeight: 30)
                .background(Color.white.opacity(0.09), in: Capsule())

                Button("Clear") {
                    withAnimation(HushrelayMotion.settleAnimation(reduceMotion: reduceMotion)) {
                        dictation.clearTranscript()
                    }
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(HushrelayTheme.textMuted)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(minHeight: 30)
                .background(Color.white.opacity(0.055), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(
            HushrelayTheme.bgBase,
            in: RoundedRectangle(cornerRadius: HushrelayTheme.cardRadius, style: .continuous)
        )
    }

    // MARK: - Cold-Start Handoff Screen (unified bar + home-indicator swipe cue)

    private var keyboardHandoffView: some View {
        GeometryReader { geo in
            let bottomInset: CGFloat = Self.simulatesHomeButtonDevice ? 0 : geo.safeAreaInsets.bottom
            let hasHomeIndicator = bottomInset > 0

            let mode = appStageMode
            let showScope = handoffScopePhase != .hidden
            let showRecordingControls = mode == .recording
            let showFailedRetry = mode == .failed
            let showPreparing = mode == .preparing
            let status = handoffStatusLine
            let showHomeSwipeCue = hasHomeIndicator && (showRecordingControls || dictation.keyboardSessionEnabled)

            let handoffWellHeight: CGFloat = 52
            let handoffControlHeight: CGFloat = 38
            let handoffInset: CGFloat = 7
            let handoffCancelWidth: CGFloat = 38
            let handoffDoneWidth: CGFloat = 74
            let leadInset: Float = showRecordingControls
                ? Float(handoffInset + handoffCancelWidth + 6)
                : 0.0
            let trailInset: Float = showRecordingControls
                ? Float(handoffInset + handoffDoneWidth + 6)
                : 0.0

            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    HStack(alignment: .center, spacing: 9) {
                        HushrelayMarkView(
                            size: headerMarkSize,
                            color: showRecordingControls ? HushrelayTheme.warmPearl : HushrelayTheme.textBase
                        )

                        Text("Hushrelay")
                            .font(.title3.weight(.semibold))
                            .tracking(-0.2)
                            .foregroundStyle(HushrelayTheme.textBase)

                        Spacer()

                        Button("Settings") {
                            openedFromKeyboard = false
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(HushrelayTheme.textMuted)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .frame(minHeight: 30)
                        .background(Color.white.opacity(0.07), in: Capsule())
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    // Centered unified dictation stage platter
                    VStack(spacing: 14) {
                        ZStack {
                            HStack(spacing: 6) {
                                HushrelayStatusDot(color: HushrelayTheme.danger, size: 6.5)
                                AppRecordingClockLabel(dictation: dictation)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 4)
                            .frame(minHeight: 28)
                            .background(Color.white.opacity(0.06), in: Capsule())
                            .hushrelayTrayReveal(showRecordingControls, reduceMotion: reduceMotion, offsetY: 2)

                            Text(status ?? " ")
                                .font(.body.weight(.medium))
                                .foregroundStyle(HushrelayTheme.textMuted)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .hushrelayTrayReveal(!showRecordingControls && status != nil, reduceMotion: reduceMotion, offsetY: 2)
                        }
                        .frame(minHeight: 28)

                        ZStack {
                            ZStack {
                                HushrelayRecessedWell(isDark: true)

                                DotScopeView(
                                    phase: handoffScopePhase,
                                    tuning: .bar(leadingInset: leadInset, trailingInset: trailInset, fade: 30.0, spacing: 3.5),
                                    drawPlate: false,
                                    loudnessProvider: { [weak dictation] in dictation?.loudnessDB ?? -120.0 }
                                )
                                .clipShape(Capsule())
                                .allowsHitTesting(false)

                                HStack(spacing: 10) {
                                    Button {
                                        withAnimation(HushrelayMotion.stageAnimation(reduceMotion: reduceMotion)) {
                                            dictation.cancelCurrentJob()
                                        }
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(HushrelayTheme.textMuted)
                                            .frame(width: handoffCancelWidth, height: handoffControlHeight)
                                            .background(Color.white.opacity(0.085), in: Circle())
                                            .frame(minWidth: 44, minHeight: handoffWellHeight, alignment: .leading)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Cancel")
                                    .hushrelayControlReveal(
                                        showRecordingControls,
                                        reduceMotion: reduceMotion,
                                        scale: 0.90,
                                        blur: 2.5,
                                        anchor: .leading
                                    )

                                    Spacer(minLength: 0)

                                    Button {
                                        withAnimation(HushrelayMotion.stageAnimation(reduceMotion: reduceMotion)) {
                                            dictation.finishRecording()
                                        }
                                    } label: {
                                        Text("Done")
                                            .font(.body.weight(.semibold))
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.85)
                                            .foregroundStyle(HushrelayTheme.textBase)
                                            .frame(width: handoffDoneWidth, height: handoffControlHeight)
                                            .background(Color.white.opacity(0.15), in: Capsule())
                                            .frame(minHeight: handoffWellHeight, alignment: .trailing)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .hushrelayControlReveal(
                                        showRecordingControls,
                                        reduceMotion: reduceMotion,
                                        scale: 0.90,
                                        blur: 2.5,
                                        anchor: .trailing
                                    )
                                }
                                .padding(.horizontal, handoffInset)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: handoffWellHeight)
                            .clipShape(Capsule())
                            .hushrelayControlReveal(showScope, reduceMotion: reduceMotion, scale: 0.96, blur: 0.0)

                            VStack(spacing: 12) {
                                ProgressView(value: dictation.modelPreparation.fractionCompleted)
                                    .tint(HushrelayTheme.textBase)
                                    .frame(maxWidth: 200)
                                    .hushrelayControlReveal(showPreparing, reduceMotion: reduceMotion, scale: 0.96, blur: 2.0)

                                Button("Try again") {
                                    withAnimation(HushrelayMotion.stageAnimation(reduceMotion: reduceMotion)) {
                                        dictation.prepareModel()
                                    }
                                }
                                .font(.body.weight(.semibold))
                                .foregroundStyle(HushrelayTheme.textBase)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 6)
                                .frame(minHeight: 38)
                                .background(Color.white.opacity(0.15), in: Capsule())
                                .buttonStyle(.plain)
                                .hushrelayControlReveal(showFailedRetry, reduceMotion: reduceMotion, scale: 0.94, blur: 2.5)
                            }
                            .hushrelayControlReveal(showPreparing || showFailedRetry, reduceMotion: reduceMotion, scale: 0.96, blur: 2.5)
                        }
                        .frame(minHeight: handoffWellHeight)
                    }
                    .frame(maxWidth: .infinity)

                    Spacer()
                }
                .frame(maxWidth: 500)
                .padding(.horizontal, HushrelayTheme.pageMargin)
                .padding(.top, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Full-bottom-width Home-Indicator return cue (21 pt flush with screen bottom => center 10.5 pt
                // above bottom edge, aligned dead-on the iOS Home Indicator pill across the full screen width).
                if hasHomeIndicator {
                    VStack(spacing: 3) {
                        Text("Swipe bar to return")
                            .font(.caption.weight(.medium))
                            .tracking(0.1)
                            .foregroundStyle(HushrelayTheme.textFaint)
                            .opacity(showHomeSwipeCue ? 1 : 0)

                        DotSwipeCueView(isActive: showHomeSwipeCue)
                            .frame(width: geo.size.width, height: 21)
                    }
                    .allowsHitTesting(false)
                    .offset(y: bottomInset)
                }
            }
            .animation(HushrelayMotion.stageAnimation(reduceMotion: reduceMotion), value: mode)
            .animation(HushrelayMotion.settleAnimation(reduceMotion: reduceMotion), value: showHomeSwipeCue)
        }
        .persistentSystemOverlays(.hidden)
    }

    // MARK: - Pieces

    /// `offer`: a language (BCP 47) that works here, when the one chosen doesn't yet.
    private func errorBanner(_ message: String, offer: String? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.body)
                .foregroundStyle(HushrelayTheme.danger)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(HushrelayTheme.textBase)
            Spacer(minLength: 0)
            if let offer {
                Button("Use \(SpeechModelUnavailable.interfaceName(offer))") {
                    dictation.useOfferedLanguage()
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(HushrelayTheme.textBase)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(minHeight: 30)
                .background(Color.white.opacity(0.09), in: Capsule())
                .buttonStyle(.plain)
                .fixedSize()
            }
        }
        .padding(14)
        .background(
            HushrelayTheme.dangerSurface,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private func noticeBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle.fill")
                .font(.body)
                .foregroundStyle(HushrelayTheme.textMuted)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(HushrelayTheme.textBase)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            Color.white.opacity(0.055),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private var primaryActionLabel: String {
        dictation.primaryActionPreparesModel ? String(localized: "Set up") : String(localized: "Dictate")
    }

    private var primaryActionIcon: String {
        dictation.primaryActionPreparesModel ? "arrow.down" : "mic.fill"
    }

    private var handoffStatusLine: String? {
        if let notice = dictation.handoffNotice {
            return notice
        }
        switch dictation.phase {
        case .failed(let message):
            return message
        case .requestingPermission:
            return String(localized: "Allow microphone access")
        case .preparingModel:
            return dictation.modelPreparation.detail
        case .transcribing:
            return String(localized: "Transcribing…")
        case .ready where dictation.keyboardSessionEnabled:
            return String(localized: "Ready")
        default:
            return nil
        }
    }
}

#Preview {
    ContentView(
        dictation: DictationController.shared,
        openedFromKeyboard: .constant(false),
        showSetup: .constant(false)
    )
}
