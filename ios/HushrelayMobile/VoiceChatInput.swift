import AVFAudio
import Foundation

/// Operates on the echo-cancelled microphone signal. Require a sustained
/// increase over the noise floor, not just a click or a single loud frame.
nonisolated struct VoiceInterruptionDetector {
    private var floor: Float = -64
    private var speech = 0.0
    private var quiet = 0.0
    private(set) var detected = false

    mutating func sample(db: Float, duration: Double) {
        guard !detected, db.isFinite, duration > 0 else { return }
        let threshold = max(-40, min(-26, floor + 12))
        if db > threshold {
            quiet = 0
            speech += min(0.1, duration)
            detected = speech >= 0.18
        } else {
            quiet += duration
            if quiet >= 0.09 { speech = 0 }
            floor += (max(-80, db) - floor) * 0.12
        }
    }
}

/// A short rolling window stays in memory. Only after the user takes the
/// floor do we write the normal temporary dictation WAV, including the onset.
nonisolated final class VoiceChatSamples: @unchecked Sendable {
    private let lock = NSLock()
    private let rate: Double
    private var detector = VoiceInterruptionDetector()
    private var pending = [Data]()
    private var frames = 0
    private var writer: KeyboardPCMFile?
    private var level: Float = -120
    private var closed = false

    init(rate: Double) { self.rate = rate }

    var detected: Bool { lock.withLock { detector.detected } }
    var db: Float { lock.withLock { level } }
    var duration: Double { lock.withLock { Double(frames) / rate } }

    func append(_ samples: UnsafeBufferPointer<Float>) {
        guard !samples.isEmpty else { return }
        var sum: Float = 0
        var pcm = Data(count: samples.count * 2)
        pcm.withUnsafeMutableBytes { raw in
            let output = raw.bindMemory(to: Int16.self)
            for i in samples.indices {
                let sample = samples[i].isFinite ? min(1, max(-1, samples[i])) : 0
                sum += sample * sample
                output[i] = Int16(sample * 32767)
            }
        }
        let db = 10 * log10(max(1e-12, sum / Float(samples.count)))
        lock.withLock {
            guard !closed else { return }
            level = db
            frames += samples.count
            if let writer {
                writer.append(pcm)
            } else {
                detector.sample(db: db, duration: Double(samples.count) / rate)
                pending.append(pcm)
                while let first = pending.first, frames - first.count / 2 >= Int(rate * 0.5) {
                    frames -= first.count / 2
                    pending.removeFirst()
                }
            }
        }
    }

    func commit(to url: URL) throws {
        let file = try KeyboardPCMFile(url: url, inputSampleRate: rate)
        lock.withLock {
            writer = file
            for chunk in pending { file.append(chunk) }
            pending.removeAll()
        }
    }

    func finish() {
        let file = lock.withLock {
            closed = true
            pending.removeAll()
            return writer
        }
        file?.close()
    }
}

/// The same voice-processing engine renders the reply and receives the mic.
/// Transferring this object to dictation stops output without reopening input.
@MainActor
final class VoiceChatInput: ActiveAudioCapture {
    let engine: AVAudioEngine
    private let samples: VoiceChatSamples
    private(set) var url: URL
    private var stopped = false
    var detected: Bool { samples.detected }
    var currentTime: TimeInterval { samples.duration }
    var isRecording: Bool { engine.isRunning && !stopped }
    func averagePowerDB() -> Float { samples.db }
    func normalizedPowerLevel() -> Float { max(0, min(1, (samples.db + 48) / 48)) }

    init(engine: AVAudioEngine, microphone: MicrophoneChoice) throws {
        self.engine = engine
        url = FileManager.default.temporaryDirectory.appendingPathComponent("hushrelay-chat-\(UUID().uuidString).wav")
        let session = AVAudioSession.sharedInstance()
        var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothA2DP]
        if microphone.allowsBluetooth { options.insert(.allowBluetoothHFP) }
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
        try session.setActive(true)
        let inputs = session.availableInputs ?? []
        if let selected = MicrophoneRoute.capture(microphone, from: inputs.map(Microphone.init)) {
            try session.setPreferredInput(inputs.first { $0.uid == selected.uid })
        }
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)
        let format = input.outputFormat(forBus: 0)
        guard input.isVoiceProcessingEnabled, format.sampleRate > 0, format.channelCount > 0,
              !format.isInterleaved, format.commonFormat == .pcmFormatFloat32 else {
            throw CocoaError(.coderInvalidValue)
        }
        let source = VoiceChatSamples(rate: format.sampleRate)
        samples = source
        input.installTap(onBus: 0, bufferSize: 1024, format: nil, block: Self.tap(source))
    }

    nonisolated private static func tap(_ source: VoiceChatSamples) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let channel = buffer.floatChannelData?[0] else { return }
            source.append(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
    }

    func commit() throws {
        try samples.commit(to: url)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        samples.finish()
    }
}
