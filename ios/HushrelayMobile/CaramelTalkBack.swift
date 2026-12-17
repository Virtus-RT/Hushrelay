import AVFAudio
import CaramelTTS
import Foundation
import Observation
import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Why reply generation can or cannot run on this iPhone. Caramel-2 speech
/// synthesis itself only needs the bundled weights; answers need Apple's
/// on-device model (iOS 26+, Apple Intelligence on).
nonisolated enum CaramelReplyAvailability: Equatable, Sendable {
    case available
    case requiresIOS26
    case deviceNotEligible
    case appleIntelligenceOff
    case modelNotReady
    case unavailable

    static var current: Self {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *) else { return .requiresIOS26 }
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case .unavailable(.deviceNotEligible):
            return .deviceNotEligible
        case .unavailable(.appleIntelligenceNotEnabled):
            return .appleIntelligenceOff
        case .unavailable(.modelNotReady):
            return .modelNotReady
        case .unavailable:
            return .unavailable
        }
        #else
        return .requiresIOS26
        #endif
    }

    var isAvailable: Bool { self == .available }

    var reason: String? {
        switch self {
        case .available: nil
        case .requiresIOS26: String(localized: "Answers need iOS 26")
        case .deviceNotEligible: String(localized: "Answers aren't available on this iPhone")
        case .appleIntelligenceOff: String(localized: "Turn on Apple Intelligence for answers")
        case .modelNotReady: String(localized: "Open-ended answers need the on-device model. Check Apple Intelligence & Siri in Settings")
        case .unavailable: String(localized: "Answers aren't available right now")
        }
    }
}

/// On-device reply writer: Apple's Foundation Models session, a fresh session per
/// reply so nothing is retained, with instructions that keep the answer short,
/// spoken, and free of markup. Caramel-2 then speaks it with the chosen voice.
enum CaramelReplyWriter {
    nonisolated static let instructions = """
    You are Hushrelay, a friendly voice assistant speaking out loud to the person who just talked to you. \
    Answer directly in one or two short spoken sentences, under 30 words. \
    Use plain spoken English with no markdown, lists, emoji, stage directions, or quotation marks. \
    Write numbers as words. Be warm, specific, and natural; if you are unsure, say so briefly.
    """

    /// Exact product questions have known answers even without Apple Intelligence.
    static func builtInAnswer(_ prompt: String) -> String? {
        let question = prompt.lowercased().split { !$0.isLetter && !$0.isNumber }
            .joined(separator: " ").replacingOccurrences(of: "hush relay", with: "hushrelay")
        switch question {
        case "what is hushrelay", "what s hushrelay", "tell me about hushrelay":
            return "I can turn your voice into text. Now I can talk back to you."
        case "does hushrelay work offline", "does hushrelay need the internet":
            return "Once your models are ready, you can dictate and hear replies right on your phone."
        case "how do i turn off talk back", "how do i turn off talkback":
            return "Open Settings, go to Labs, and turn off Talk back with Caramel."
        default:
            return nil
        }
    }

    static func reply(history: [CaramelTalkBackController.Turn], prompt: String, availability: CaramelReplyAvailability) async throws -> String {
        guard availability.isAvailable else {
            throw CaramelTalkBackError.replyUnavailable(availability.reason)
        }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            var lines: [String] = []
            for turn in history.suffix(4) {
                lines.append("Person: \(turn.user)")
                lines.append("You: \(turn.assistant)")
            }
            lines.append("Person: \(prompt)")
            lines.append("You:")
            let session = LanguageModelSession(model: model, instructions: instructions)
            let response = try await session.respond(
                to: lines.joined(separator: "\n"),
                options: GenerationOptions(temperature: 0.7, maximumResponseTokens: 90)
            ).content
            let spoken = SpokenReply.clean(response)
            guard !spoken.isEmpty else {
                throw CaramelTalkBackError.emptyReply
            }
            return spoken
        }
        #endif
        throw CaramelTalkBackError.replyUnavailable(availability.reason)
    }
}

enum CaramelTalkBackError: Error, LocalizedError {
    case replyUnavailable(String?)
    case emptyReply
    case missingModelFolder
    case missingModelWeights
    case unsupportedPlatform

    var errorDescription: String? {
        switch self {
        case .replyUnavailable(let reason):
            reason ?? String(localized: "Answers aren't available right now")
        case .emptyReply:
            String(localized: "The answer came back empty. Try again.")
        case .missingModelFolder:
            String(localized: "Caramel-2 isn't installed in this build")
        case .missingModelWeights:
            String(localized: "Caramel-2's voice files are missing. Run ios/scripts/fetch-caramel.sh")
        case .unsupportedPlatform:
            String(localized: "Caramel-2's voice runs on a physical iPhone, not the Simulator")
        }
    }
}

/// Turns a written model reply into text Caramel-2 can speak cleanly.
nonisolated enum SpokenReply {
    static func clean(_ raw: String) -> String {
        var text = raw
        // Drop a leading "Assistant:" / "Hushrelay:" label if the model echoed one.
        for prefix in ["Assistant:", "Hushrelay:", "You:"] {
            if text.hasPrefix(prefix) {
                text.removeFirst(prefix.count)
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let replacements: [(String, String)] = [
            ("**", ""), ("__", ""), ("`", ""), ("*", ""), ("#", ""),
            (" — ", ", "), (" – ", ", "), ("—", ", "), ("–", ", "), ("…", "..."),
            ("“", "\""), ("”", "\""), ("’", "'"),
        ]
        for (from, to) in replacements {
            text = text.replacingOccurrences(of: from, with: to)
        }
        text = text.replacingOccurrences(of: " ,", with: ",")
        text = text.replacingOccurrences(of: " .", with: ".")
        while text.contains("  ") {
            text = text.replacingOccurrences(of: "  ", with: " ")
        }
        // Keep spoken replies to a comfortable length for the voice model.
        let limit = 320
        if text.count > limit {
            let clipped = String(text.prefix(limit))
            if let stop = clipped.lastIndex(where: { ".!?".contains($0) }) {
                text = String(clipped[...stop])
            } else {
                text = clipped
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
protocol CaramelAudioOutput: AnyObject {
    var onDrained: (() -> Void)? { get set }
    func beginStream() throws
    func enqueue(_ samples: [Float])
    func finishStream()
    func stop()
}

/// Streams Caramel-2's 48 kHz chunks into AVAudioPlayerNode as they arrive, so
/// the first words play while the rest of the line is still being synthesised.
@MainActor
final class CaramelSpeechPlayer: CaramelAudioOutput {
    private lazy var engine = AVAudioEngine()
    private lazy var node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    private var attached = false
    private var pendingBuffers = 0
    private var streamFinished = true
    private var generation = 0
    var onDrained: (() -> Void)?

    private func prepareIfNeeded() throws {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        }
        try session.setActive(true)
        if !attached {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            attached = true
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        if !node.isPlaying {
            node.play()
        }
    }

    func beginStream() throws {
        stop()
        do {
            try prepareIfNeeded()
        } catch {
            deactivateIfOwned()
            throw error
        }
        generation &+= 1
        pendingBuffers = 0
        streamFinished = false
    }

    func enqueue(_ samples: [Float]) {
        guard !samples.isEmpty, samples.count <= Int(UInt32.max) else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let channel = buffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { source in
                channel.update(from: source.baseAddress!, count: samples.count)
            }
        }
        pendingBuffers += 1
        let bufferGeneration = generation
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.bufferFinished(bufferGeneration)
            }
        }
    }

    func finishStream() {
        streamFinished = true
        if pendingBuffers == 0 {
            finishIfDrained()
        }
    }

    private func bufferFinished(_ bufferGeneration: Int) {
        guard bufferGeneration == generation else { return }
        pendingBuffers = max(0, pendingBuffers - 1)
        finishIfDrained()
    }

    private func finishIfDrained() {
        guard streamFinished, pendingBuffers == 0 else { return }
        node.stop()
        if engine.isRunning {
            engine.pause()
        }
        deactivateIfOwned()
        onDrained?()
    }

    /// Leave a warm-mic session alone; only give up the session we switched to playback.
    private func deactivateIfOwned() {
        let session = AVAudioSession.sharedInstance()
        guard session.category != .playAndRecord else { return }
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    func stop() {
        guard attached else { return }
        let wasActive = engine.isRunning || node.isPlaying
        generation &+= 1
        streamFinished = true
        pendingBuffers = 0
        node.stop()
        if engine.isRunning {
            engine.pause()
        }
        if wasActive {
            deactivateIfOwned()
        }
    }
}

/// Talk back with Caramel-2: dictates -> on-device answer -> Caramel-2 speaks it.
/// Off until Labs › Talk back with Caramel-2 is turned on.
@MainActor
@Observable
final class CaramelTalkBackController {
    struct Turn: Identifiable, Equatable, Sendable {
        let id: UUID
        let user: String
        let assistant: String

        init(id: UUID = UUID(), user: String, assistant: String) {
            self.id = id
            self.user = user
            self.assistant = assistant
        }
    }

    enum State: Equatable {
        case idle
        case loadingModel
        case thinking
        case speaking
        case failed(String)

        var isBusy: Bool {
            self == .loadingModel || self == .thinking || self == .speaking
        }
    }

    static let shared = CaramelTalkBackController()

    /// MLX's Metal backend has no usable device in the iOS Simulator; the voice
    /// runtime is enabled only on physical iPhones.
    static var runtimeSupported: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return true
        #endif
    }

    private let settings: CaramelTalkBackSettings
    private let player: any CaramelAudioOutput
    @ObservationIgnored private var engine: CaramelEngine?
    @ObservationIgnored private var responseTask: Task<Void, Never>?
    @ObservationIgnored private var loading: Task<CaramelEngine, Error>?

    var isEnabled: Bool {
        didSet {
            settings.isEnabled = isEnabled
            if !isEnabled {
                clear()
                draft = ""
                engine = nil
            }
        }
    }
    var voice: String { didSet { settings.voice = voice } }
    var tone: String { didSet { settings.tone = tone } }
    var draft = ""
    var replyText = ""
    var lastPrompt = ""
    private(set) var state: State = .idle
    private(set) var turns: [Turn] = []
    // SystemLanguageModel is Observable. Read it in the view's observation scope
    // so an asset download completing can update Home without another dictation.
    var availability: CaramelReplyAvailability { isEnabled ? .current : .unavailable }

    init(settings: CaramelTalkBackSettings = CaramelTalkBackSettings(),
         player: any CaramelAudioOutput = CaramelSpeechPlayer()) {
        self.player = player
        self.settings = settings
        self.isEnabled = settings.isEnabled
        self.voice = settings.voice
        self.tone = settings.tone
        player.onDrained = { [weak self] in
            guard let self, self.state == .speaking else { return }
            self.state = .idle
        }
    }

    var isSpeaking: Bool { state == .speaking }

    var selectedTone: CaramelTone {
        CaramelTone(rawValue: tone) ?? .normal
    }

    var selectedVoice: CaramelVoice {
        CaramelVoice(rawValue: voice) ?? .female
    }

    /// Where the bundled quantized checkpoint lives: the app bundle's
    /// CaramelWeights folder, or Application Support/CaramelWeights on a device.
    static func bundledWeightsDirectory() -> URL? {
        let manager = FileManager.default
        if let url = Bundle.main.url(forResource: "CaramelWeights", withExtension: nil),
           manager.fileExists(atPath: url.appendingPathComponent("model.safetensors").path) {
            return url
        }
        if let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let url = support.appendingPathComponent("CaramelWeights", isDirectory: true)
            if manager.fileExists(atPath: url.appendingPathComponent("model.safetensors").path) {
                return url
            }
        }
        return nil
    }

    static var hasLocalReplies: Bool {
        guard runtimeSupported, let directory = bundledWeightsDirectory() else { return false }
        return LocalReply.installed(in: directory)
    }

    var hasVoiceWeights: Bool { Self.bundledWeightsDirectory() != nil }

    var voiceRuntimeAvailable: Bool { Self.runtimeSupported && hasVoiceWeights }

    static var runtimeUnavailableReason: String? {
        if !runtimeSupported { return CaramelTalkBackError.unsupportedPlatform.localizedDescription }
        if bundledWeightsDirectory() == nil {
            return String(localized: "Caramel-2's voice files are missing. Run ios/scripts/fetch-caramel.sh")
        }
        return nil
    }

    /// Called once per completed Home dictation, even for repeated questions.
    func transcriptDidArrive(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEnabled, voiceRuntimeAvailable, !trimmed.isEmpty else { return }
        stop()
        let knownAnswer = CaramelReplyWriter.builtInAnswer(trimmed)
        guard availability.isAvailable || knownAnswer != nil || Self.hasLocalReplies else {
            state = .idle
            return
        }
        state = .thinking
        responseTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.runAnswer(to: trimmed, knownAnswer: knownAnswer)
        }
    }

    private func runAnswer(to prompt: String, knownAnswer: String?) async {
        guard let weights = Self.bundledWeightsDirectory() else {
            state = .failed(CaramelTalkBackError.missingModelWeights.localizedDescription)
            return
        }
        lastPrompt = prompt
        do {
            state = .thinking
            let reply: String
            if let knownAnswer {
                reply = knownAnswer
            } else if !availability.isAvailable, Self.hasLocalReplies {
                let history = turns.suffix(2).map { ($0.user, $0.assistant) }
                let task = Task.detached(priority: .userInitiated) {
                    try LocalReply.answer(in: weights, prompt: prompt, history: history)
                }
                let text = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
                reply = SpokenReply.clean(text)
                guard !reply.isEmpty else { throw CaramelTalkBackError.emptyReply }
            } else {
                reply = try await CaramelReplyWriter.reply(
                    history: turns, prompt: prompt, availability: availability)
            }
            guard !Task.isCancelled else { return }
            let model = try await loadEngine(weights: weights)
            try Task.checkCancellation()
            replyText = reply
            turns.append(Turn(user: prompt, assistant: reply))
            if turns.count > 8 { turns.removeFirst(turns.count - 8) }
            try await speak(text: reply, engine: model)
        } catch is CancellationError {
            guard !Task.isCancelled else { return }
            stop()
        } catch {
            guard !Task.isCancelled else { return }
            player.stop()
            state = .failed(Self.message(for: error))
        }
    }

    /// Speaks whatever is typed in the card, without asking the language model.
    func speakDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEnabled, !text.isEmpty else { return }
        guard text.utf8.count <= 1024, text.count <= 320 else {
            stop()
            state = .failed(String(localized: "Try a shorter line of up to 320 characters."))
            return
        }
        replyText = text
        lastPrompt = ""
        speakText(text)
    }

    /// Replays the current reply or typed line without asking the language model again.
    func replayLastReply() {
        let text = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEnabled, !text.isEmpty else { return }
        speakText(text)
    }

    private func speakText(_ text: String) {
        responseTask?.cancel()
        player.stop()
        responseTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            guard let weights = Self.bundledWeightsDirectory() else {
                self.state = .failed(CaramelTalkBackError.missingModelWeights.localizedDescription)
                return
            }
            do {
                let model = try await self.loadEngine(weights: weights)
                guard !Task.isCancelled else { return }
                try await self.speak(text: text, engine: model)
            } catch is CancellationError {
                guard !Task.isCancelled else { return }
                self.stop()
            } catch {
                guard !Task.isCancelled else { return }
                self.player.stop()
                self.state = .failed(Self.message(for: error))
            }
        }
    }

    func stop() {
        responseTask?.cancel()
        responseTask = nil
        player.stop()
        if state == .speaking || state == .thinking || state == .loadingModel {
            state = .idle
        }
    }

    func clear() {
        stop()
        turns.removeAll()
        replyText = ""
        lastPrompt = ""
        state = .idle
    }

    private func loadEngine(weights: URL) async throws -> CaramelEngine {
        guard Self.runtimeSupported else { throw CaramelTalkBackError.unsupportedPlatform }
        if let engine { return engine }
        state = .loadingModel
        if let loading { return try await loading.value }
        let task = Task.detached(priority: .userInitiated) {
            try CaramelEngine(weightsDirectory: weights)
        }
        loading = task
        defer { loading = nil }
        let loaded = try await task.value
        if isEnabled { engine = loaded }
        return loaded
    }

    private func speak(text: String, engine: CaramelEngine) async throws {
        state = .speaking
        try player.beginStream()
        let voice = self.voice
        let tone = self.selectedTone
        let stream = AsyncThrowingStream<[Float], Error> { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    try engine.stream(text: text, voice: voice, tone: tone, steps: 7) { chunk in
                        if Task.isCancelled { return false }
                        continuation.yield(chunk)
                        return !Task.isCancelled
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        for try await chunk in stream {
            try Task.checkCancellation()
            player.enqueue(chunk)
        }
        try Task.checkCancellation()
        player.finishStream()
    }

    private static func message(for error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return error.localizedDescription
    }
}

/// Home card for Labs › Talk back with Caramel-2: status, the latest spoken
/// reply, replay/stop, voice and tone choices, and a box to make Caramel-2 say
/// anything even when Apple Intelligence answers aren't available.
struct CaramelTalkBackCard: View {
    @Bindable var controller: CaramelTalkBackController
    let chat: VoiceChat
    let dictation: DictationController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var draftFocused: Bool

    private var statusLine: String {
        switch controller.state {
        case .idle:
            if let runtime = CaramelTalkBackController.runtimeUnavailableReason {
                return runtime
            }
            if !controller.availability.isAvailable, CaramelTalkBackController.hasLocalReplies {
                return String(localized: "Ready for questions. Qwen answers on this iPhone.")
            }
            if let reason = controller.availability.reason {
                return reason + ". " + String(localized: "Try asking “What is Hushrelay?”")
            }
            return String(localized: "Ready for questions.")
        case .loadingModel: return String(localized: "Loading Caramel-2…")
        case .thinking: return String(localized: "Thinking…")
        case .speaking: return String(localized: "Speaking…")
        case .failed(let message): return message
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "waveform.badge.mic")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(HushrelayTheme.warmPearl)
                Text("Talk back")
                    .font(.headline)
                    .foregroundStyle(HushrelayTheme.textBase)
                Spacer()
                Text("Caramel-2")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(HushrelayTheme.textMuted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.07), in: Capsule())
                if controller.state.isBusy && !chat.active {
                    Button("Stop") {
                        controller.stop()
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(HushrelayTheme.textBase)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .frame(minHeight: 30)
                    .background(Color.white.opacity(0.09), in: Capsule())
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop talking")
                }
            }

            VoiceChatControls(chat: chat, dictation: dictation, voice: controller)
            if !chat.active || controller.state.isBusy {
                Text(statusLine)
                    .font(.footnote)
                    .foregroundStyle(controller.state.isBusy ? HushrelayTheme.warmPearl : HushrelayTheme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("caramel-talkback-status")
            }

            if !controller.replyText.isEmpty {
                Text(controller.replyText)
                    .font(.body)
                    .lineSpacing(3)
                    .foregroundStyle(HushrelayTheme.textBase)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(HushrelayTheme.layer01, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityIdentifier("caramel-talkback-reply")
            }

            HStack(spacing: 8) {
                Picker("Voice", selection: $controller.voice) {
                    Text("Female").tag(CaramelVoice.female.rawValue)
                    Text("Male").tag(CaramelVoice.male.rawValue)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 160)
                .accessibilityLabel("Caramel-2 voice")

                Menu {
                    ForEach(CaramelTone.allCases, id: \.rawValue) { tone in
                        Button {
                            controller.tone = tone.rawValue
                        } label: {
                            if controller.tone == tone.rawValue {
                                Label(tone.title, systemImage: "checkmark")
                            } else {
                                Text(tone.title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(controller.selectedTone.title)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(HushrelayTheme.textBase)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 32)
                    .background(Color.white.opacity(0.07), in: Capsule())
                }
                .accessibilityLabel("Caramel-2 tone")

                Spacer(minLength: 0)

                if !chat.active && !controller.replyText.isEmpty && !controller.state.isBusy {
                    Button {
                        controller.replayLastReply()
                    } label: {
                        Label("Replay", systemImage: "arrow.counterclockwise")
                            .labelStyle(.iconOnly)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(HushrelayTheme.textBase)
                            .frame(width: 34, height: 32)
                            .background(Color.white.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Replay reply")
                }
            }

            HStack(spacing: 8) {
                TextField("Say something…", text: $controller.draft)
                    .focused($draftFocused)
                    .font(.body)
                    .foregroundStyle(HushrelayTheme.textBase)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .onSubmit {
                        controller.speakDraft()
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 38)
                    .background(
                        HushrelayTheme.layer01,
                        in: RoundedRectangle(cornerRadius: HushrelayTheme.controlRadius, style: .continuous)
                    )
                    .accessibilityLabel("Text for Caramel-2 to say")
                    .accessibilityIdentifier("caramel-say-text")
                Button {
                    draftFocused = false
                    controller.speakDraft()
                } label: {
                    Image(systemName: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(HushrelayTheme.textBase)
                        .frame(width: 38, height: 38)
                        .background(Color.white.opacity(0.11), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(
                    controller.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || controller.state.isBusy
                        || !controller.voiceRuntimeAvailable)
                .accessibilityLabel("Speak with Caramel-2")
                .accessibilityIdentifier("caramel-speak-button")
            }
            .disabled(chat.active || dictation.phase.isBusy)
        }
        .padding(16)
        .background(
            HushrelayTheme.bgBase,
            in: RoundedRectangle(cornerRadius: HushrelayTheme.cardRadius, style: .continuous)
        )
        .animation(HushrelayMotion.settleAnimation(reduceMotion: reduceMotion), value: controller.state)
    }
}

extension CaramelTone {
    var title: String {
        switch self {
        case .normal: String(localized: "Normal")
        case .thinking: String(localized: "Thinking")
        case .happy: String(localized: "Happy")
        case .excited: String(localized: "Excited")
        case .serious: String(localized: "Serious")
        case .shout: String(localized: "Shout")
        }
    }
}
