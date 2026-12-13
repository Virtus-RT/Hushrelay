import AVFAudio
import Foundation
import os

/// Records the iPhone's microphone for a meeting, in 16 kHz mono chunks of about 20 to 40 s, or 4 to 15 s
/// with speakers told apart (`MeetingChunker`), each a WAV file in a private temporary folder that the caller reads and
/// deletes once it is transcribed. The audio session keeps Hushrelay running in the background
/// (`UIBackgroundModes: audio`). Only the microphone: other apps' call audio isn't available to it.
@MainActor
final class MeetingRecorder {
    struct Chunk: Sendable, Equatable {
        let url: URL
        /// Milliseconds from the moment Record was pressed.
        let startMs: Int
        let endMs: Int
    }

    enum RecorderError: Error {
        case noMicrophone
    }

    private static let log = Logger(subsystem: "dev.hushrelay.ios", category: "meeting-recorder")

    private let engine = AVAudioEngine()
    private var writer: MeetingChunkWriter?
    private var observers: [NSObjectProtocol] = []
    private(set) var isRunning = false
    /// Whether a phone call or another app has the microphone for now.
    var onInterruption: ((Bool) -> Void)?

    /// Starts the microphone; each finished chunk goes to `onChunk` from any thread.
    func start(
        folder: URL,
        startedAt: Date,
        chunker: MeetingChunker = MeetingChunker(),
        onChunk: @escaping @Sendable (Chunk) -> Void
    ) throws {
        guard !isRunning else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP])
        try session.setActive(true)

        writer = MeetingChunkWriter(folder: folder, startedAt: startedAt, chunker: chunker, emit: onChunk)
        do {
            try startEngine()
        } catch {
            writer = nil
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
        isRunning = true
        installObservers()
    }

    /// Stops the microphone and hands over the last chunk.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers = []
        stopEngine()
        writer?.finish()
        writer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func startEngine() throws {
        guard let writer else { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecorderError.noMicrophone }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4_096, format: format) { buffer, _ in
            writer.process(buffer)
        }
        engine.prepare()
        try engine.start()
    }

    private func stopEngine() {
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
    }

    private func installObservers() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init)
            MainActor.assumeIsolated { self?.interruption(type, options: options) }
        })
        // A route change (headphones, a Bluetooth microphone) can move the hardware to another
        // format; the tap is installed again for it and the writer converts whatever arrives.
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.configurationChanged() }
        })
    }

    private func interruption(_ type: AVAudioSession.InterruptionType?, options: AVAudioSession.InterruptionOptions?) {
        guard isRunning else { return }
        switch type {
        case .began:
            // The audio between the last chunk and now is kept: the chunk ends here.
            writer?.endChunk()
            onInterruption?(true)
        case .ended:
            guard options?.contains(.shouldResume) ?? true else { return }
            resume()
        default:
            break
        }
    }

    private func configurationChanged() {
        guard isRunning else { return }
        writer?.endChunk()
        resume()
    }

    private func resume() {
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try startEngine()
            onInterruption?(false)
        } catch {
            Self.log.error("meeting_resume_failed code=\((error as NSError).code, privacy: .public)")
        }
    }
}

/// Converts what the microphone gives to 16 kHz mono, writes it to the current chunk's file, and
/// ends the chunk where `MeetingChunker` says. `process` runs on the audio thread.
nonisolated final class MeetingChunkWriter: @unchecked Sendable {
    /// A chunk with less sound than this never reaches the speech model.
    static let silentLevel: Float = 0.002
    /// Less than this much audio isn't worth a transcription.
    static let minimumFrames = 12_800

    private let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: MeetingChunker.sampleRate, channels: 1, interleaved: false
    )!
    private let fileSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: MeetingChunker.sampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsFloatKey: false,
    ]

    private let lock = NSLock()
    private let folder: URL
    private let startedAt: Date
    private let emit: @Sendable (MeetingRecorder.Chunk) -> Void
    private var file: AVAudioFile?
    private var fileURL: URL?
    private var chunkStartMs = 0
    private var index = 0
    private var peak: Float = 0
    private var chunker: MeetingChunker
    private var converter: AVAudioConverter?

    init(
        folder: URL,
        startedAt: Date,
        chunker: MeetingChunker = MeetingChunker(),
        emit: @escaping @Sendable (MeetingRecorder.Chunk) -> Void
    ) {
        self.folder = folder
        self.startedAt = startedAt
        self.chunker = chunker
        self.emit = emit
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let converted = convert(buffer), converted.frameLength > 0, let samples = converted.floatChannelData?[0] else { return }
        let count = Int(converted.frameLength)
        var sum: Float = 0
        for sample in UnsafeBufferPointer(start: samples, count: count) { sum += sample * sample }
        let level = (sum / Float(count)).squareRoot()

        if file == nil {
            index += 1
            let url = folder.appendingPathComponent("chunk-\(index).wav")
            guard let created = try? AVAudioFile(
                forWriting: url, settings: fileSettings, commonFormat: .pcmFormatFloat32, interleaved: false
            ) else { return }
            file = created
            fileURL = url
            let heardMs = Int(Double(count) / MeetingChunker.sampleRate * 1000)
            chunkStartMs = max(0, Int(Date().timeIntervalSince(startedAt) * 1000) - heardMs)
            peak = 0
        }
        try? file?.write(from: converted)
        peak = max(peak, level)
        if chunker.add(frames: count, level: level) { closeChunk() }
    }

    /// Ends the chunk being written now, if any, and hands it on.
    func endChunk() {
        lock.lock()
        defer { lock.unlock() }
        closeChunk()
    }

    func finish() {
        endChunk()
    }

    private func closeChunk() {
        guard let url = fileURL else { return }
        file = nil
        fileURL = nil
        let frames = chunker.frames
        chunker.reset()
        guard frames >= Self.minimumFrames, peak >= Self.silentLevel else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let endMs = chunkStartMs + Int(Double(frames) / MeetingChunker.sampleRate * 1000)
        emit(MeetingRecorder.Chunk(url: url, startMs: chunkStartMs, endMs: endMs))
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
        }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * MeetingChunker.sampleRate / buffer.format.sampleRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var supplied = false
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        return status == .error ? nil : output
    }
}
