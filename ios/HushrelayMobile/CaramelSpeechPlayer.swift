import AVFAudio
import Foundation

@MainActor
protocol CaramelAudioOutput: AnyObject {
    var onDrained: (() -> Void)? { get set }
    func beginStream(chat: DictationController?) throws
    func enqueue(_ samples: [Float])
    func finishStream()
    func stop()
}

/// Queue complete 48 kHz sentences so generation can continue during playback.
@MainActor
final class CaramelSpeechPlayer: CaramelAudioOutput {
    private lazy var engine = AVAudioEngine()
    private lazy var node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    private var attached = false
    private(set) var input: VoiceChatInput?
    private weak var chatOwner: DictationController?
    private var ownerGeneration: UInt64?

    private func resetGraph() {
        engine = AVAudioEngine()
        node = AVAudioPlayerNode()
        attached = false
    }

    /// Keep the microphone running through the handoff, including the speech
    /// that triggered the interrupt. Old playback callbacks are invalidated.
    func takeInput() -> VoiceChatInput? {
        guard let input else { return nil }
        generation &+= 1
        node.stop()
        self.input = nil
        chatOwner = nil
        resetGraph()
        return input
    }

    private func closeInput() {
        input?.stop()
        input = nil
        resetGraph()
        if let chatOwner, ownerGeneration == chatOwner.jobGeneration {
            chatOwner.restoreAudioAfterCapture()
        }
        chatOwner = nil
    }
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
    }

    func beginStream(chat: DictationController?) throws {
        stop()
        if let chat, !chat.phase.isBusy, chat.audio.recordPermission == .granted {
            chatOwner = chat
            ownerGeneration = chat.jobGeneration
            chat.audio.stopKeepalive()
            resetGraph()
            do {
                input = try VoiceChatInput(engine: engine, microphone: chat.microphone)
                try prepareIfNeeded()
            } catch {
                // A route without voice processing still supports tap to interrupt.
                closeInput()
            }
        }
        do {
            if input == nil { try prepareIfNeeded() }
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
        if !node.isPlaying { node.play() }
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
        if input != nil {
            closeInput()
        } else {
            engine.pause()
            deactivateIfOwned()
        }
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
        if input != nil {
            closeInput()
        } else if wasActive {
            engine.pause()
            deactivateIfOwned()
        }
    }
}
