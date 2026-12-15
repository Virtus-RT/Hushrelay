import AVFAudio
import Foundation
import os

/// Records the iPhone's built-in microphone for a meeting, in 16 kHz mono turns
/// (`MeetingTurnDetector`): each stretch of speech is a WAV file in a private temporary folder
/// that the caller reads and deletes once it is transcribed, and the silence between turns is
/// never written. The audio session keeps Hushrelay running in the background
/// (`UIBackgroundModes: audio`). Only the microphone: other apps' call audio isn't available to it.
@MainActor
final class MeetingRecorder {
    struct Turn: Sendable, Equatable {
        let url: URL
        /// Milliseconds from the moment Record was pressed.
        let startMs: Int
        let endMs: Int
    }

    enum RecorderError: Error {
        case noMicrophone
    }

    enum Interruption: Equatable {
        case began
        case ended(shouldResume: Bool)
    }

    private static let log = Logger(subsystem: "dev.hushrelay.ios", category: "meeting-recorder")

    private let engine = AVAudioEngine()
    private var writer: MeetingTurnWriter?
    private var observers: [NSObjectProtocol] = []
    private(set) var isRunning = false
    /// false while paused, by hand or by a call: no audio is heard.
    private(set) var isListening = false
    /// A phone call or another app took the microphone, or let go of it.
    var onInterruption: ((Interruption) -> Void)?
    /// The microphone in use, as iOS names it ("iPhone Microphone").
    private(set) var inputName: String?

    /// Starts the microphone; each finished turn goes to `onTurn` from any thread, timed by `clock`.
    /// `detector` cuts turns shorter with speakers told apart (`MeetingTurnDetector.speakers`).
    func start(
        folder: URL,
        clock: MeetingSharedClock,
        detector: MeetingTurnDetector = MeetingTurnDetector(),
        onTurn: @escaping @Sendable (Turn) -> Void
    ) throws {
        guard !isRunning else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let session = AVAudioSession.sharedInstance()
        // No Bluetooth hands-free route: AirPods as the microphone would hear only the person
        // wearing them, and the room is what a meeting records.
        try session.setCategory(.playAndRecord, mode: .default, options: [])
        try session.setActive(true)
        preferBuiltInMicrophone(session)

        writer = MeetingTurnWriter(folder: folder, clock: clock, detector: detector, emit: onTurn)
        do {
            try startEngine()
        } catch {
            writer = nil
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
        isRunning = true
        isListening = true
        installObservers()
    }

    /// Ends the turn being written and stops the microphone. A pause by hand also lets go of the
    /// audio session, so iOS shows no microphone in use; a call's pause keeps it, to hear the call end.
    func pause(releasingSession: Bool) {
        guard isRunning else { return }
        isListening = false
        writer?.endTurn()
        stopEngine()
        if releasingSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// Starts the microphone again after a pause; throws while a call still has it.
    func resume() throws {
        guard isRunning else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setActive(true)
        preferBuiltInMicrophone(session)
        try startEngine()
        isListening = true
    }

    /// Stops the microphone and hands over the last turn.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        isListening = false
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers = []
        stopEngine()
        writer?.finish()
        writer = nil
        inputName = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// The iPhone's own microphone when there is one: a wired or USB microphone the person plugs
    /// in is the only other input the session offers, and the built-in one still wins.
    private func preferBuiltInMicrophone(_ session: AVAudioSession) {
        let inputs = session.availableInputs ?? []
        if let index = MeetingInput.preferredIndex(inputs.map(\.portType)) {
            try? session.setPreferredInput(inputs[index])
        }
        inputName = session.currentRoute.inputs.first?.portName
    }

    private func startEngine() throws {
        guard let writer else { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecorderError.noMicrophone }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4_096, format: format, block: Self.tapBlock(for: writer))
        engine.prepare()
        try engine.start()
    }

    /// The tap runs on the audio thread. A closure written inline here would inherit this class's
    /// main-actor isolation under Swift 6, and the runtime would trap the first time audio arrives.
    nonisolated private static func tapBlock(for writer: MeetingTurnWriter) -> @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void {
        { buffer, _ in writer.process(buffer) }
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
        // A route change (a wired headset, a USB microphone) can move the hardware to another
        // format; the tap is installed again for it and the writer converts whatever arrives.
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.configurationChanged() }
        })
    }

    private func interruption(_ type: AVAudioSession.InterruptionType?, options: AVAudioSession.InterruptionOptions?) {
        guard isRunning else { return }
        switch type {
        case .began:
            // The audio between the last turn and now is kept: the turn ends here.
            writer?.endTurn()
            onInterruption?(.began)
        case .ended:
            onInterruption?(.ended(shouldResume: options?.contains(.shouldResume) ?? true))
        default:
            break
        }
    }

    private func configurationChanged() {
        guard isRunning, isListening else { return }
        writer?.endTurn()
        do {
            try resume()
        } catch {
            Self.log.error("meeting_resume_failed code=\((error as NSError).code, privacy: .public)")
        }
    }
}

nonisolated enum MeetingInput {
    /// The built-in microphone among the session's inputs; nil leaves the system's choice.
    static func preferredIndex(_ ports: [AVAudioSession.Port]) -> Int? {
        ports.firstIndex(of: .builtInMic)
    }
}

/// Converts what the microphone gives to 16 kHz mono, keeps a short pre-roll of the silence
/// before speech so a turn's first word isn't clipped, writes each turn to its own file, and ends
/// it where `MeetingTurnDetector` says. `process` runs on the audio thread. Times come from the
/// audio itself, re-anchored to the meeting's clock after a pause, which doesn't count paused time.
/// With no clock (a file being imported) they are the audio's own, from its first frame.
nonisolated final class MeetingTurnWriter: @unchecked Sendable {
    /// A turn with less sound than this never reaches the speech model.
    static let silentLevel: Float = 0.002
    /// Less speech than this (a cough, a door) isn't worth a transcription.
    static let minimumSpeechFrames = 6_400
    static let preRollFrames = 4_800
    /// What is kept of the pause after the last word.
    static let tailFrames = 3_200

    private let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: MeetingTurnDetector.sampleRate, channels: 1, interleaved: false
    )!
    private let fileSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: MeetingTurnDetector.sampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsFloatKey: false,
    ]

    private let lock = NSLock()
    private let folder: URL
    private let clock: MeetingSharedClock?
    private let emit: @Sendable (MeetingRecorder.Turn) -> Void
    private var file: AVAudioFile?
    private var fileURL: URL?
    private var turnStartMs = 0
    private var writtenFrames = 0
    private var index = 0
    private var peak: Float = 0
    private var detector: MeetingTurnDetector
    private var converter: AVAudioConverter?
    private var preRoll: [AVAudioPCMBuffer] = []
    /// Where the audio clock stands: milliseconds from Record at `clockFrames` frames ago.
    private var clockBaseMs: Int?
    private var clockFrames = 0

    init(
        folder: URL,
        clock: MeetingSharedClock?,
        detector: MeetingTurnDetector = MeetingTurnDetector(),
        emit: @escaping @Sendable (MeetingRecorder.Turn) -> Void
    ) {
        self.folder = folder
        self.clock = clock
        self.detector = detector
        self.emit = emit
        if clock == nil { clockBaseMs = 0 }
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let converted = convert(buffer), converted.frameLength > 0, let samples = converted.floatChannelData?[0] else { return }
        let count = Int(converted.frameLength)
        var sum: Float = 0
        for sample in UnsafeBufferPointer(start: samples, count: count) { sum += sample * sample }
        let level = (sum / Float(count)).squareRoot()
        if clockBaseMs == nil {
            clockBaseMs = max(0, (clock?.elapsedMs() ?? 0) - Self.ms(count))
            clockFrames = 0
        }
        let bufferStartMs = (clockBaseMs ?? 0) + Self.ms(clockFrames)
        clockFrames += count

        switch detector.add(frames: count, level: level) {
        case .outside:
            preRoll.append(converted)
            while preRoll.dropFirst().reduce(0, { $0 + Int($1.frameLength) }) >= Self.preRollFrames { preRoll.removeFirst() }
        case .start:
            let rolled = preRoll.reduce(0) { $0 + Int($1.frameLength) }
            guard openTurn(startMs: max(0, bufferStartMs - Self.ms(rolled))) else { return }
            for earlier in preRoll { write(earlier) }
            preRoll = []
            write(converted)
            peak = level
        case .inside:
            write(converted)
            peak = max(peak, level)
        case .end(let trailingSilence):
            write(converted)
            closeTurn(trailingSilence: trailingSilence)
        }
    }

    /// Ends the turn being written now, if any, and hands it on. The next audio re-anchors the clock.
    func endTurn() {
        lock.lock()
        defer { lock.unlock() }
        closeTurn(trailingSilence: detector.trailingSilence)
        detector.reset()
        preRoll = []
        clockBaseMs = nil
    }

    func finish() {
        endTurn()
    }

    private static func ms(_ frames: Int) -> Int {
        Int(Double(frames) / MeetingTurnDetector.sampleRate * 1000)
    }

    private func openTurn(startMs: Int) -> Bool {
        index += 1
        let url = folder.appendingPathComponent("turn-\(index).wav")
        guard let created = try? AVAudioFile(
            forWriting: url, settings: fileSettings, commonFormat: .pcmFormatFloat32, interleaved: false
        ) else { return false }
        file = created
        fileURL = url
        turnStartMs = startMs
        writtenFrames = 0
        return true
    }

    private func write(_ buffer: AVAudioPCMBuffer) {
        guard let file else { return }
        do {
            try file.write(from: buffer)
            writtenFrames += Int(buffer.frameLength)
        } catch {}
    }

    private func closeTurn(trailingSilence: Int) {
        guard let url = fileURL else { return }
        file = nil
        fileURL = nil
        let heardFrames = writtenFrames - min(trailingSilence, writtenFrames)
        guard heardFrames >= Self.minimumSpeechFrames, peak >= Self.silentLevel else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let endMs = turnStartMs + Self.ms(min(writtenFrames, heardFrames + Self.tailFrames))
        emit(MeetingRecorder.Turn(url: url, startMs: turnStartMs, endMs: endMs))
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
        }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * MeetingTurnDetector.sampleRate / buffer.format.sampleRate) + 64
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
