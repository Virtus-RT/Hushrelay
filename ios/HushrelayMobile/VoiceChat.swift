import AVFAudio
import Observation
import SwiftUI

/// Endpoint detection uses the existing recorder meter. A brief click can't
/// start a turn, and a short hesitation doesn't cut a sentence in half.
struct VoiceChatEndpoint {
    enum Decision { case listen, send, timeout }
    private var lastVoice: TimeInterval?
    private var voiced: TimeInterval = 0
    private var previous: TimeInterval = 0
    private var floor: Float = -70

    init(speechAlreadyDetected: Bool = false) {
        if speechAlreadyDetected {
            voiced = 0.18
            lastVoice = 0.5
        }
    }

    mutating func sample(db: Float, at time: TimeInterval) -> Decision {
        let elapsed = min(0.1, max(0, time - previous))
        previous = time
        // Track quieter syllables once a voice is established.
        let threshold = min(-28, max(-62, floor + 8)) - (voiced >= 0.16 ? 3 : 0)
        if db.isFinite, db > threshold {
            if let lastVoice, time - lastVoice > 0.4, voiced < 0.16 { voiced = 0 }
            voiced += elapsed
            lastVoice = time
        } else if db.isFinite, db > -90 {
            floor += (db - floor) * 0.15
        }
        guard voiced >= 0.16, let lastVoice else { return time >= 12 ? .timeout : .listen }
        return time - lastVoice >= 1.1 || time >= 30 ? .send : .listen
    }
}

/// Only the foreground Home card starts a chat. Each turn owns one normal
/// dictation job. Never cancel a replacement job from the keyboard or Siri.
@MainActor
@Observable
final class VoiceChat {
    enum Phase { case off, listening, replying, betweenTurns }
    private(set) var phase: Phase = .off
    private(set) var timedOut = false
    var active: Bool { phase != .off }
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64?

    func begin(_ dictation: DictationController, _ voice: CaramelTalkBackController) {
        guard !active, voice.isEnabled, voice.voiceRuntimeAvailable, !voice.state.isBusy,
              dictation.isModelReady, !dictation.phase.isBusy else { return }
        voice.clear()
        timedOut = false
        listen(dictation, voice)
    }

    private func listen(_ dictation: DictationController, _ voice: CaramelTalkBackController,
                        input: VoiceChatInput? = nil) {
        guard voice.isEnabled, dictation.isModelReady, !dictation.phase.isBusy,
              generation == nil || generation == dictation.jobGeneration else {
            end(dictation, voice)
            return
        }
        phase = .listening
        let previous = dictation.completedHomeDictations
        let heardSpeech = input?.detected == true
        dictation.startRecording(chatInput: input)
        generation = dictation.jobGeneration
        task = Task { [weak self] in
            var endpoint = VoiceChatEndpoint(speechAlreadyDetected: heardSpeech)
            while !Task.isCancelled {
                guard let self, self.phase == .listening else { return }
                guard self.generation == dictation.jobGeneration else {
                    self.end(dictation, voice)
                    return
                }
                switch dictation.phase {
                case .recording:
                    switch endpoint.sample(db: dictation.loudnessDB, at: dictation.recordingDuration) {
                    case .listen: break
                    case .send: dictation.finishRecording()
                    case .timeout:
                        self.timedOut = true
                        self.end(dictation, voice)
                        return
                    }
                case .requestingPermission, .transcribing: break
                default:
                    // A successful turn is delivered by Home's completion observer.
                    if dictation.completedHomeDictations == previous {
                        self.end(dictation, voice)
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    func completed(_ dictation: DictationController, _ voice: CaramelTalkBackController) {
        if active {
            guard phase == .listening, generation == dictation.jobGeneration else {
                end(dictation, voice)
                return
            }
            task?.cancel()
            phase = .replying
        }
        voice.transcriptDidArrive(dictation.transcript, chat: active ? dictation : nil)
        if active && !voice.state.isBusy { end(dictation, voice) }
    }

    func interrupt(_ dictation: DictationController, _ voice: CaramelTalkBackController) {
        guard phase == .replying, voice.state.isBusy else { return }
        guard generation == dictation.jobGeneration, !dictation.phase.isBusy, dictation.isModelReady else {
            end(dictation, voice)
            return
        }
        task?.cancel()
        let input = voice.interruptReply()
        listen(dictation, voice, input: input)
    }

    func voiceChanged(from old: CaramelTalkBackController.State, _ dictation: DictationController,
                      _ voice: CaramelTalkBackController) {
        guard phase == .replying else { return }
        if voice.isSpeaking, let input = voice.interruptibleInput {
            task?.cancel()
            task = Task { [weak self, weak input] in
                while !Task.isCancelled, voice.isSpeaking, let input, self?.phase == .replying {
                    if input.detected {
                        self?.interrupt(dictation, voice)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(25))
                }
            }
            return
        }
        guard !voice.state.isBusy else { return }
        task?.cancel()
        guard old == .speaking, voice.state == .idle else {
            end(dictation, voice)
            return
        }
        phase = .betweenTurns
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.phase == .betweenTurns else { return }
            self.listen(dictation, voice)
        }
    }

    func end(_ dictation: DictationController, _ voice: CaramelTalkBackController) {
        guard active else { return }
        task?.cancel()
        task = nil
        let ownsCapture = phase == .listening && generation == dictation.jobGeneration
        phase = .off
        generation = nil
        if ownsCapture, dictation.phase.isBusy { dictation.cancelCurrentJob() }
        voice.stop()
    }
}

struct VoiceChatControls: View {
    let chat: VoiceChat
    let dictation: DictationController
    let voice: CaramelTalkBackController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let canStart = voice.voiceRuntimeAvailable && !voice.state.isBusy
                && dictation.isModelReady && !dictation.phase.isBusy
            Button {
                if chat.active { chat.end(dictation, voice) }
                else { chat.begin(dictation, voice) }
            } label: {
                Label(chat.active ? "End chat" : "Start chat",
                      systemImage: chat.active ? "stop.fill" : "mic.fill")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .foregroundStyle(HushrelayTheme.bgDeep)
                    .background(HushrelayTheme.warmPearl, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("caramel-chat")
            .disabled(!chat.active && !canStart)
            .opacity(chat.active || canStart ? 1 : 0.5)

            if chat.phase == .listening {
                Text(dictation.phase == .transcribing ? "Transcribing…" : "Listening… Pause to send.")
            } else if chat.phase == .replying {
                Button {
                    chat.interrupt(dictation, voice)
                } label: {
                    Label("Interrupt", systemImage: "waveform")
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(HushrelayTheme.textBase)
                        .background(HushrelayTheme.layer01, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("caramel-interrupt")
                if voice.isSpeaking && voice.interruptibleInput != nil {
                    Text("Speak to interrupt, or tap Interrupt.")
                }
            } else if chat.active {
                Text("Listening again…")
            } else if chat.timedOut {
                Text("Chat ended after twelve seconds without speech.")
            } else {
                Text("Pause for a reply. You can speak over it to interrupt.")
            }
        }
        .font(.footnote)
        .foregroundStyle(HushrelayTheme.textMuted)
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            if note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                chat.end(dictation, voice)
            }
        }
    }
}
