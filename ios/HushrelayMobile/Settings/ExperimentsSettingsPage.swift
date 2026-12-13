import SwiftUI

/// Settings › Labs: the experiments Hushrelay keeps, grouped by domain (Dictation, Output, Keyboard
/// layout, Typing), off until turned on, except Learn where I tap (Adaptive touch), which is on until
/// turned off. They live in the App Group so the keyboard reads them too. The rest were promoted or
/// pinned off (`RetiredLabs`); Clipboard history lives in Settings › Keyboard.
struct ExperimentsSettingsPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revision = 0
    @State private var cleanupAvailability = AppleIntelligenceCleanupAvailability.current
    @State private var adaptiveTouchStatus = AdaptiveTouchStatus.sessionOnly
    @State private var showingDiagnostics = false
    @State private var choosingProvider = false
    @State private var checkingAstra = false
    @State private var astraUnavailable = false
    @State private var confirmingAstra = false
    @State private var confirmingStream = false
    @State private var checkingStream = false
    @State private var streamUnavailable = false
    @State private var confirmingPhrases = false
    @State private var checkingPhrases = false
    @State private var phrasesUnavailable = false
    @State private var confirmingWork = false
    @State private var checkingWork = false
    @State private var workUnavailable = false
    @State private var confirmingTouchReset = false
    @State private var signatureDraft = SignatureSettings().signedText

    private func toggleBinding(_ get: @escaping () -> Bool, _ set: @escaping (Bool) -> Void) -> Binding<Bool> {
        Binding(
            get: {
                _ = revision
                return get()
            },
            set: { value in
                set(value)
                revision += 1
            }
        )
    }

    private func keyboardBinding(_ keyPath: WritableKeyPath<FullKeyboardSettings, Bool>) -> Binding<Bool> {
        toggleBinding(
            { FullKeyboardSettings()[keyPath: keyPath] },
            {
                var current = FullKeyboardSettings()
                current[keyPath: keyPath] = $0
            }
        )
    }

    /// Adaptive touch as the keyboard runs it: on until turned off, though without Full
    /// Access only once turned on here (`AdaptiveTouchSettings.isEnabled(fullAccess:)`).
    private var adaptiveTouchOn: Bool {
        _ = revision
        return AdaptiveTouchSettings().isEnabled(fullAccess: KeyboardBridge().fullAccessSeenAt != nil)
    }

    private var astraEnabled: Bool {
        _ = revision
        return AstraDictation().isEnabled
    }

    private var selectedProvider: AstraProvider? {
        _ = revision
        return AstraDictation().selectedProvider
    }

    private var provider: AstraProvider { selectedProvider ?? .legacy }

    private var providerRow: some View {
        Button { choosingProvider = true } label: {
            HStack(spacing: 12) {
                SettingsRowLabel(title: String(localized: "Provider"))
                Spacer(minLength: 8)
                Text(verbatim: selectedProvider?.name ?? String(localized: "Choose a provider"))
                    .foregroundStyle(HushrelayTheme.textMuted)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(HushrelayTheme.textMuted)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(checkingAstra || checkingStream || checkingPhrases || checkingWork)
        .sheet(isPresented: $choosingProvider) {
            DictationProviderPicker(current: selectedProvider) { selection in
                AstraDictation().selectProvider(selection)
                revision += 1
            }
        }
    }

    private var suggestionBlocksOn: Bool {
        _ = revision
        return SuggestionBlockSettings().isEnabled
    }

    private var keyboardThemesOn: Bool {
        _ = revision
        return FullKeyboardSettings().keyboardThemesEnabled
    }

    var body: some View {
        SettingsPageScaffold(title: "Labs") {
            dictationSection
            outputSection
            layoutSection
            typingSection

            // Testers tell the team how an experiment went (absent without a report key).
            if Feedback.isAvailable {
                SettingsCard {
                    FeedbackRow(screen: "Settings › Labs", dictation: DictationController.shared)
                }
                .padding(.top, 8)
            }
        }
        .animation(HushrelayMotion.settleAnimation(reduceMotion: reduceMotion), value: adaptiveTouchOn)
        .animation(HushrelayMotion.settleAnimation(reduceMotion: reduceMotion), value: keyboardThemesOn)
        .animation(HushrelayMotion.settleAnimation(reduceMotion: reduceMotion), value: suggestionBlocksOn)
        .onAppear {
            cleanupAvailability = AppleIntelligenceCleanupAvailability.current
            refreshAdaptiveTouchStatus()
            revision += 1
        }
    }

    private var workRow: some View {
        SettingsToggleRow(
            title: String(localized: "Work context"),
            detail: checkingWork ? String(localized: "Checking the work profile…")
                : String(localized: "Use your relay’s names, projects and technical terms. Dictate for up to 60 seconds."),
            isOn: toggleBinding({ AstraDictation().usesWorkContext }, { on in
                if on { confirmingWork = true } else { AstraDictation().usesWorkContext = false }
            })
        )
        .disabled(checkingWork || checkingStream || checkingPhrases)
        .task(id: checkingWork) {
            guard checkingWork else { return }
            let lab = AstraDictation()
            let ready = await lab.ready(streaming: lab.streamsAudio, phrases: lab.transcribesPhrases, context: true)
            guard !Task.isCancelled else { return }
            checkingWork = false
            if ready && lab.isEnabled {
                lab.usesWorkContext = true
                revision += 1
            } else {
                workUnavailable = true
            }
        }
        .alert("Share your work profile with \(provider.name)?", isPresented: $confirmingWork) {
            Button("Cancel", role: .cancel) {}
            Button("Turn On") { checkingWork = true }
        } message: {
            Text(AstraDictation.workDisclosure)
        }
        .alert("Work context unavailable", isPresented: $workUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check Tailscale and the work profile on your relay. Dictation still works without a profile.")
        }
    }

    private var streamRow: some View {
        SettingsToggleRow(
            title: String(localized: "Stream while speaking"),
            detail: checkingStream ? String(localized: "Checking the private server…")
                : String(localized: "Upload audio to your private server as you speak."),
            isOn: toggleBinding({ AstraDictation().streamsAudio }, { on in
                if on { confirmingStream = true } else { AstraDictation().streamsAudio = false }
            })
        )
        .disabled(checkingStream || checkingPhrases || checkingWork)
        .task(id: checkingStream) {
            guard checkingStream else { return }
            let ready = await AstraDictation().ready(streaming: true)
            guard !Task.isCancelled else { return }
            checkingStream = false
            if ready {
                AstraDictation().streamsAudio = true
                revision += 1
            } else {
                streamUnavailable = true
            }
        }
        .alert("Stream to your private server?", isPresented: $confirmingStream) {
            Button("Cancel", role: .cancel) {}
            Button("Turn On") { checkingStream = true }
        } message: {
            Text(AstraDictation().streamDisclosure)
        }
        .alert("Streaming unavailable", isPresented: $streamUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check Tailscale and your relay version. Hushrelay will still try after you stop.")
        }
    }

    private var phraseRow: some View {
        SettingsToggleRow(
            title: String(localized: "Transcribe during pauses"),
            detail: checkingPhrases ? String(localized: "Checking the private server…")
                : String(localized: "Transcribe completed phrases while you speak. You get one transcript after you stop."),
            isOn: toggleBinding({ AstraDictation().transcribesPhrases }, { on in
                if on { confirmingPhrases = true } else { AstraDictation().transcribesPhrases = false }
            })
        )
        .disabled(checkingPhrases || checkingWork)
        .task(id: checkingPhrases) {
            guard checkingPhrases else { return }
            let lab = AstraDictation()
            let ready = await lab.ready(phrases: true)
            guard !Task.isCancelled else { return }
            checkingPhrases = false
            if ready && lab.streamsAudio {
                lab.transcribesPhrases = true
                revision += 1
            } else {
                phrasesUnavailable = true
            }
        }
        .alert("Send phrases to \(provider.name) before you stop?", isPresented: $confirmingPhrases) {
            Button("Cancel", role: .cancel) {}
            Button("Turn On") { checkingPhrases = true }
        } message: {
            Text(AstraDictation().phraseDisclosure)
        }
        .alert("Phrase transcription unavailable", isPresented: $phrasesUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check Tailscale and your relay version. Hushrelay will still try after you stop.")
        }
    }

    @ViewBuilder
    private var dictationSection: some View {
        SettingsSectionHeader(title: "Dictation")

        SettingsCard {
            if AstraDictation.endpoint != nil {
                providerRow
                SettingsDivider()
            }
            if let provider = selectedProvider {
                SettingsToggleRow(
                    title: provider.dictationTitle,
                    detail: checkingAstra ? String(localized: "Checking the private server…") : String(localized: "Prefer this provider for short dictations, including auto-start. Tap the cloud or phone icon to see which engine ran."),
                    isOn: toggleBinding({ AstraDictation().isEnabled }, { on in
                        if on { confirmingAstra = true } else { AstraDictation().isEnabled = false }
                    })
                )
                .disabled(checkingAstra || checkingStream || checkingPhrases || checkingWork)
                .task(id: checkingAstra) {
                    guard checkingAstra else { return }
                    let ready = await AstraDictation().ready()
                    guard !Task.isCancelled else { return }
                    checkingAstra = false
                    if ready {
                        AstraDictation().isEnabled = true
                        revision += 1
                    } else {
                        astraUnavailable = true
                    }
                }
                .alert("Can’t reach your private server", isPresented: $astraUnavailable) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Check Tailscale and choose an available provider. Dictation is still on this iPhone.")
                }
                .alert("Send dictation audio to \(provider.name)?", isPresented: $confirmingAstra) {
                    Button("Cancel", role: .cancel) {}
                    Button("Turn On") { checkingAstra = true }
                } message: {
                    Text("Dictations up to 30 seconds, including auto-start and shortcuts, go through your relay to \(provider.name). The relay or provider may keep audio or text, even on failure. Hushrelay shares timing and outcome with the relay. Incognito stays on this iPhone.")
                }
                SettingsDivider()
                if astraEnabled {
                    if provider.context {
                        workRow
                        SettingsDivider()
                    }
                    streamRow
                    SettingsDivider()
                    if AstraDictation().streamsAudio {
                        phraseRow
                        SettingsDivider()
                    }
                    Button { showingDiagnostics = true } label: {
                        SettingsLinkLabel(title: provider.diagnosticsTitle)
                    }
                    .buttonStyle(.plain)
                    .sheet(isPresented: $showingDiagnostics) { AstraDiagnosticsView() }
                    SettingsDivider()
                }
            }

            SettingsToggleRow(
                title: String(localized: "Show what goes in"),
                detail: String(localized: "The words over the keys are provisional: the text Hushrelay inserts can read differently. This shows that text for a moment before it goes in."),
                isOn: toggleBinding(
                    { ShowWhatGoesInSettings().isEnabled },
                    { ShowWhatGoesInSettings().isEnabled = $0 }
                )
            )
            SettingsToggleRow(
                title: String(localized: "Live words from the speech model"),
                detail: String(localized: "The words over the keys come from the speech model that writes your text, so they read like what goes in. Uses more battery while you dictate."),
                isOn: toggleBinding(
                    { ParakeetLiveWordsSettings().isEnabled },
                    { ParakeetLiveWordsSettings().isEnabled = $0 }
                )
            )

            SettingsDivider()

            SettingsToggleRow(
                title: String(localized: "Voice isolation"),
                detail: String(localized: "Lets Mic Mode in Control Center isolate your voice. Other audio may go quiet, and Bluetooth headphones may drop to call quality while you dictate."),
                isOn: toggleBinding(
                    { VoiceIsolationSettings().isEnabled },
                    { VoiceIsolationSettings().isEnabled = $0 }
                )
            )

            SettingsDivider()

            SettingsToggleRow(
                title: String(localized: "Clean up with Apple Intelligence"),
                detail: cleanupAvailability.reason ?? String(localized: "Fixes misheard words on device"),
                isOn: toggleBinding(
                    { AppleIntelligenceCleanupSettings().isEnabled },
                    { AppleIntelligenceCleanupSettings().isEnabled = $0 }
                )
            )
            .disabled(!cleanupAvailability.isAvailable)

            SettingsDivider()

            SettingsToggleRow(
                title: String(localized: "14-language speech model"),
                detail: String(localized: "On-device speech model for 14 languages including Arabic, Chinese, Japanese, Korean, Vietnamese, and Greek, with automatic language detection (~418 MB on Wi-Fi)."),
                isOn: toggleBinding(
                    { CohereNanoSettings().isEnabled },
                    { enabled in
                        CohereNanoSettings().isEnabled = enabled
                        if enabled {
                            CohereNanoDownload.shared.switchTurnedOn()
                        } else {
                            CohereNanoDownload.shared.switchTurnedOff()
                        }
                        DictationController.shared.cohereNanoChanged()
                    }
                )
            )

            if cohereNanoOn || CohereNanoDownload.shared.isInstalled {
                CohereNanoStatus(download: CohereNanoDownload.shared) {
                    DictationController.shared.cohereNanoChanged()
                    revision += 1
                }
            }
        }
    }

    private var whileDictatingRow: some View {
        let _ = revision
        let selected = WhileDictatingAudioSettings().behavior
        return VStack(alignment: .leading, spacing: 4) {
            SettingsAdaptiveRow(title: String(localized: "While dictating")) {
                Menu {
                    ForEach(WhileDictatingAudioBehavior.allCases, id: \.self) { candidate in
                        Button {
                            WhileDictatingAudioSettings().behavior = candidate
                            revision += 1
                        } label: {
                            if selected == candidate {
                                Label(candidate.label, systemImage: "checkmark")
                            } else {
                                Text(candidate.label)
                            }
                        }
                    }
                } label: {
                    SettingsMenuValue(value: selected.label)
                }
                .accessibilityLabel(String(localized: "While dictating"))
            }
            Text("Controls other apps’ audio when Hushrelay records in the app, with the Action Button, or with Keep mic warm on. Without Keep mic warm, in-keyboard dictation may pause other audio.")
                .font(.footnote)
                .foregroundStyle(HushrelayTheme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 50)
    }

    @ViewBuilder
    private var outputSection: some View {
        SettingsSectionHeader(title: "Output")

        SettingsCard {
            SettingsToggleRow(
                title: String(localized: "Signature"),
                detail: String(localized: "Add a line to the end of each dictation, such as “Sent from Hushrelay”"),
                isOn: toggleBinding(
                    { SignatureSettings().isEnabled },
                    { SignatureSettings().isEnabled = $0 }
                )
            )

            if signatureOn {
                SettingsDivider()
                signatureTextRow
            }
        }
    }

    /// The saved line, or the draft while it could be saved: an invalid draft never replaces
    /// it, as on desktop and Android. Empty saves, and appends nothing.
    private var signatureTextRow: some View {
        let problem = Signature.textProblem(signatureDraft)
        return VStack(alignment: .leading, spacing: 4) {
            TextField(Signature.defaultText, text: $signatureDraft)
                .font(.body)
                .foregroundStyle(HushrelayTheme.textBase)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onChange(of: signatureDraft) { _, value in
                    guard Signature.textProblem(value) == nil else { return }
                    SignatureSettings().signedText = value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                .accessibilityIdentifier("signature-text")
                .accessibilityLabel(String(localized: "Signature"))
                .padding(.horizontal, 12)
                .frame(minHeight: 38)
                .background(
                    HushrelayTheme.layer01,
                    in: RoundedRectangle(
                        cornerRadius: HushrelayTheme.controlRadius,
                        style: .continuous
                    )
                )
            if let problem {
                Text(problem == .line
                    ? String(localized: "Use one line")
                    : String(localized: "Use 200 characters or fewer"))
                    .font(.footnote)
                    .foregroundStyle(HushrelayTheme.textMuted)
                    .accessibilityIdentifier("signature-text-problem")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 50)
    }

    private var signatureOn: Bool {
        _ = revision
        return SignatureSettings().isEnabled
    }
        }
    }

    @ViewBuilder
    private var layoutSection: some View {
        SettingsSectionHeader(title: "Keys")

        SettingsCard {
            SettingsToggleRow(
                title: String(localized: "Comma and period keys"),
                detail: String(localized: "Comma and period beside the space bar"),
                isOn: keyboardBinding(\.commaPeriodKeys)
            )

            SettingsDivider()

            SettingsToggleRow(
                title: String(localized: "No comma key"),
                detail: String(localized: "Leaves the comma off the keys beside space and the 123 page, and keeps the period"),
                isOn: keyboardBinding(\.noCommaKey)
            )

            SettingsDivider()

            SettingsToggleRow(
                title: String(localized: "Emoji favourites"),
                detail: String(localized: "Hold an emoji in the panel to pin it above your frequently used ones"),
                isOn: keyboardBinding(\.emojiFavourites)
            )

            SettingsDivider()

            SettingsToggleRow(
                title: String(localized: "Hold space to dictate"),
                detail: String(localized: "Instead of moving the cursor. A slide still switches language, and a tap still types a space"),
                isOn: keyboardBinding(\.holdSpaceDictates)
            )

            SettingsDivider()

            SettingsToggleRow(
                title: String(localized: "Numbers on row 1"),
                detail: String(localized: "Hold a top-row letter and pull straight down to type its number"),
                isOn: keyboardBinding(\.rowOneNumbers)
            )

            SettingsDivider()

            SettingsToggleRow(
                title: String(localized: "Punctuation on the period key"),
                detail: String(localized: "Holding the period offers ? and ! as well as …"),
                isOn: keyboardBinding(\.periodPunctuation)
            )

            SettingsDivider()

            SettingsToggleRow(
                title: String(localized: "Key colors"),
                isOn: keyboardBinding(\.keyboardThemesEnabled)
            )

            if keyboardThemesOn {
                SettingsDivider()
                KeyboardThemeRow(
                    theme: Binding(
                        get: {
                            _ = revision
                            return FullKeyboardSettings().keyboardTheme
                        },
                        set: { value in
                            FullKeyboardSettings().keyboardTheme = value
                            revision += 1
                        }
                    )
                )
            }
        }
    }

    @ViewBuilder
    private var typingSection: some View {
        SettingsSectionHeader(title: "Typing")

        SettingsCard {
            SettingsToggleRow(
                title: String(localized: "Learn where I tap"),
                detail: String(localized: "Moves each key's target to where you actually tap it"),
                isOn: toggleBinding(
                    { AdaptiveTouchSettings().isEnabled(fullAccess: KeyboardBridge().fullAccessSeenAt != nil) },
                    { enabled in
                        AdaptiveTouchSettings().isEnabled = enabled
                        refreshAdaptiveTouchStatus()
                    }
                )
            )

            if adaptiveTouchOn {
                Text(adaptiveTouchStatusText)
                    .font(.footnote)
                    .foregroundStyle(HushrelayTheme.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .accessibilityIdentifier("adaptive-touch-status")

                SettingsDivider()

                // Hushrelay: upstream's Labs › Shift key targets (adaptive hit-testing) isn't offered; it
                // stays off (`FullKeyboardSettings.adaptiveTouchHitTest`) until it earns a default.

                Button {
                    confirmingTouchReset = true
                } label: {
                    Text("Reset touch learning")
                        .font(.body)
                        .foregroundStyle(HushrelayTheme.danger)
                        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                        .padding(.horizontal, 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .confirmationDialog("Reset touch learning?", isPresented: $confirmingTouchReset, titleVisibility: .visible) {
                    Button("Reset touch learning", role: .destructive) {
                        AdaptiveTouchSettings().requestReset()
                        refreshAdaptiveTouchStatus()
                    }
                }
            }

            SettingsDivider()

            SettingsToggleRow(
                title: String(localized: "Two-thumb selection"),
                detail: String(localized: "While you hold the space bar to move the cursor, a second thumb selects text"),
                isOn: keyboardBinding(\.twoThumbSelection)
            )

            SettingsDivider()

            SettingsToggleRow(
                title: String(localized: "Steadier key haptics"),
                detail: String(localized: "A different way to play key taps. Try it if taps drop while you type fast."),
                isOn: keyboardBinding(\.coreHapticsKeyTicks)
            )

            SettingsDivider()

            SettingsToggleRow(
                title: String(localized: "Pull down to undo autocorrect"),
                detail: String(localized: "Drag down from the suggestion bar right after a correction to put your word back"),
                isOn: keyboardBinding(\.pullDownToUndoAutocorrect)
            )

            SettingsDivider()

            SettingsToggleRow(
                title: String(localized: "Emoji shortcodes"),
                detail: String(localized: "Type a colon and a name, like :pizza, to pick an emoji"),
                isOn: keyboardBinding(\.emojiShortcodes)
            )

            SettingsDivider()

            SettingsToggleRow(
                title: String(localized: "Don't suggest words"),
                detail: String(localized: "Hold a suggested word to stop the keyboard offering it"),
                isOn: toggleBinding(
                    { SuggestionBlockSettings().isEnabled },
                    { SuggestionBlockSettings().isEnabled = $0 }
                )
            )

            if suggestionBlocksOn {
                SuggestionBlocksEditor()
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
    }

    private var adaptiveTouchStatusText: String {
        switch adaptiveTouchStatus {
        case .sessionOnly:
            String(localized: "Without Full Access, resets when the keyboard closes")
        case .learning(let taps):
            String(localized: "Learning: \(taps) of \(AdaptiveTouchModel.activeTaps) taps")
        case .active:
            String(localized: "Active, using your own key centers")
        }
    }

    private func refreshAdaptiveTouchStatus() {
        adaptiveTouchStatus = SettingsSnapshotFixture.adaptiveTouchStatus
            ?? AdaptiveTouchStatus.current(fullAccessConfirmed: KeyboardBridge().fullAccessSeenAt != nil)
    }
}

/// Experiments › Key colors: the colour the full keyboard's keys take while it's on.
private struct KeyboardThemeRow: View {
    @Binding var theme: KeyboardTheme

    var body: some View {
        HStack(spacing: 12) {
            SettingsRowLabel(title: String(localized: "Color"))
            Spacer(minLength: 8)
            Menu {
                ForEach(KeyboardTheme.allCases, id: \.self) { option in
                    Button {
                        theme = option
                    } label: {
                        if theme == option {
                            Label(option.name, systemImage: "checkmark")
                        } else {
                            Text(option.name)
                        }
                    }
                }
            } label: {
                SettingsMenuValue(value: theme.name)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
    }
}
