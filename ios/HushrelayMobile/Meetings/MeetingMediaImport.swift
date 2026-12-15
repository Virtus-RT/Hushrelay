import AVFoundation
import CoreMedia
import Foundation

/// Why a file can't become a meeting, in words for the person.
nonisolated enum MeetingMediaProblem: Error, Equatable, Sendable {
    case missing
    case folder
    case notDownloaded
    case unsupported
    case protected
    case noAudio
    case unreadable
    case empty
    case tooLong
    case noSpeech

    var message: String {
        switch self {
        case .missing: String(localized: "The file is no longer there.")
        case .folder: String(localized: "That's a folder, not an audio or video file.")
        case .notDownloaded: String(localized: "The file is in iCloud and couldn't be downloaded. Download it in Files, then try again.")
        case .unsupported: String(localized: "Hushrelay can't read this kind of file. Try an audio or video file such as M4A, MP3, WAV, MOV or MP4.")
        case .protected: String(localized: "This file is copy-protected, so Hushrelay can't read its sound.")
        case .noAudio: String(localized: "This video has no sound to transcribe.")
        case .unreadable: String(localized: "Hushrelay couldn't read the sound in this file.")
        case .empty: String(localized: "This file has no sound in it.")
        case .tooLong: String(localized: "This file is longer than 24 hours. Split it, then import the parts.")
        case .noSpeech: String(localized: "Hushrelay heard no speech in this file.")
        }
    }
}

/// What Hushrelay learns about a file before it opens it.
nonisolated struct MeetingMediaFileFacts: Equatable, Sendable {
    var exists: Bool
    var isDirectory = false
    var isUbiquitous = false
    var isDownloaded = true
    var kind: MeetingMediaKind?
}

/// What the file's media says about itself once it is opened.
nonisolated struct MeetingMediaAssetFacts: Equatable, Sendable {
    var kind: MeetingMediaKind
    var isReadable: Bool
    var isProtected: Bool
    var audioTracks: Int
    var durationMs: Int
}

/// The checks every imported file passes, in order, before a frame of it is read.
nonisolated enum MeetingMediaCheck {
    /// Most recorders' ceiling; the meeting file allows 48 hours.
    static let maxDurationMs = 24 * 3_600_000

    static func file(_ facts: MeetingMediaFileFacts) -> MeetingMediaProblem? {
        guard facts.exists else { return .missing }
        if facts.isDirectory { return .folder }
        guard facts.kind != nil else { return .unsupported }
        if facts.isUbiquitous, !facts.isDownloaded { return .notDownloaded }
        return nil
    }

    static func asset(_ facts: MeetingMediaAssetFacts) -> MeetingMediaProblem? {
        if facts.isProtected { return .protected }
        if facts.audioTracks == 0 { return facts.kind == .video ? .noAudio : .unreadable }
        if !facts.isReadable { return .unreadable }
        if facts.durationMs <= 0 { return .empty }
        if facts.durationMs > maxDurationMs { return .tooLong }
        return nil
    }

    static func facts(of url: URL) -> MeetingMediaFileFacts {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return MeetingMediaFileFacts(exists: false, kind: MeetingMediaKind.of(url))
        }
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        return MeetingMediaFileFacts(
            exists: true,
            isDirectory: isDirectory.boolValue,
            isUbiquitous: values?.isUbiquitousItem ?? false,
            isDownloaded: values?.ubiquitousItemDownloadingStatus.map { $0 != .notDownloaded } ?? true,
            kind: MeetingMediaKind.of(url)
        )
    }

    /// Asks iCloud for a file that isn't on this iPhone yet and waits for it, at most `timeout`.
    static func download(_ url: URL, timeout: Duration = .seconds(600)) async throws {
        try FileManager.default.startDownloadingUbiquitousItem(at: url)
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            try Task.checkCancellation()
            var fresh = url
            fresh.removeAllCachedResourceValues()
            if let status = try? fresh.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
               status != .notDownloaded {
                return
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw MeetingMediaProblem.notDownloaded
    }
}

/// Turns an audio or video file into a meeting on this iPhone: the sound track is decoded in
/// steps, resampled to 16 kHz mono (`StreamingAudioResampler`), cut into turns where people speak
/// (`MeetingTurnDetector`, `MeetingTurnWriter`), and each turn is transcribed by the meeting's own
/// engine (`MeetingTranscribing`) and deleted at once. The file is read where it is and never
/// copied; only one turn at a time exists as audio. Between turns it waits while `canUseModel`
/// says dictation or a meeting has the speech model.
@MainActor
struct MeetingMediaTranscription {
    let url: URL
    let name: String
    let kind: MeetingMediaKind
    let transcriber: any MeetingTranscribing
    let canUseModel: @MainActor () -> Bool
    let progress: @MainActor (Double) -> Void
    var now = Date()

    func run() async throws -> StoredMeeting {
        var facts = MeetingMediaCheck.facts(of: url)
        // The kind was told when the file arrived; a shortcut's file may have no extension.
        facts.kind = kind
        if facts.isUbiquitous, !facts.isDownloaded, facts.exists, !facts.isDirectory, facts.kind != nil {
            try await MeetingMediaCheck.download(url)
            facts.isDownloaded = true
        }
        if let problem = MeetingMediaCheck.file(facts) { throw problem }

        let asset = AVURLAsset(url: url)
        let opened = try await Self.open(asset, kind: kind)
        if let problem = MeetingMediaCheck.asset(opened.facts) { throw problem }
        guard let track = opened.track else { throw MeetingMediaProblem.unreadable }
        let start = await Self.creationDate(asset) ?? now

        let folder = MeetingController.audioRoot.appendingPathComponent("import-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let decoder = try MeetingMediaDecoder(asset: asset, track: track, format: opened.format, folder: folder)
        defer { decoder.cancel() }

        var stored = StoredMeeting(meeting: Self.newMeeting(start: start, title: name), status: .processing)
        stored.language = transcriber.languageIdentifier
        stored.fromMedia = true
        let durationMs = opened.facts.durationMs
        var failedTurns = 0
        while true {
            try Task.checkCancellation()
            let step = try await Task.detached(priority: .userInitiated) { try decoder.read() }.value
            for turn in step.turns {
                defer { try? FileManager.default.removeItem(at: turn.url) }
                try Task.checkCancellation()
                while !canUseModel() { try await Task.sleep(for: .milliseconds(500)) }
                let heard: MeetingHeard?
                do {
                    heard = try await transcriber.transcribe(turn.url, vocabulary: [])
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // A turn the model couldn't hear is a gap, as when recording.
                    failedTurns += 1
                    continue
                }
                guard let heard else { continue }
                stored.meeting.segments += MeetingPipeline.segments(
                    turnStartMs: turn.startMs, turnEndMs: turn.endMs, heard: heard, language: transcriber.languageIdentifier
                )
            }
            progress(durationMs > 0 ? min(1, Double(step.readMs) / Double(durationMs)) : 0)
            if step.finished { break }
        }
        guard !stored.meeting.segments.isEmpty else {
            throw failedTurns > 0 ? MeetingMediaProblem.unreadable : MeetingMediaProblem.noSpeech
        }
        return MeetingPipeline.endTranscript(stored, durationMs: durationMs)
    }

    /// The meeting starts when the file says it was made; the time zone is this iPhone's.
    static func newMeeting(start date: Date, title: String) -> HushrelayMeeting {
        let zone = TimeZone.current
        let utcMs = min(max(0, Int(date.timeIntervalSince1970 * 1000)), HushrelayMeetingReader.Limit.startUtcMs)
        let start = HushrelayMeetingStart(utcMs: utcMs, offsetSeconds: zone.secondsFromGMT(for: date), timeZone: zone.identifier)
        var meeting = HushrelayMeeting(id: UUID().uuidString.lowercased(), start: start, durationMs: 0)
        let cleaned = MeetingText.sanitize(title)
        meeting.title = HushrelayWordsText.hasLetterOrDigit(cleaned) ? String(cleaned.prefix(120)) : MeetingTitle.make(start: start)
        meeting.device = MeetingDevice.current()
        meeting.cleanup = .rules
        return meeting
    }

    struct Opened: @unchecked Sendable {
        var facts: MeetingMediaAssetFacts
        var track: AVAssetTrack?
        var format: MeetingMediaDecoder.Format
    }

    static func open(_ asset: AVURLAsset, kind: MeetingMediaKind) async throws -> Opened {
        let readable: Bool
        let protected: Bool
        let duration: CMTime
        let tracks: [AVAssetTrack]
        do {
            (readable, protected, duration) = try await asset.load(.isReadable, .hasProtectedContent, .duration)
            tracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            throw MeetingMediaProblem.unreadable
        }
        let durationMs = duration.isNumeric ? Int(duration.seconds * 1000) : 0
        var format = MeetingMediaDecoder.Format(sampleRate: 48_000, channels: 1)
        if let track = tracks.first, let description = try? await track.load(.formatDescriptions).first,
           let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
            format = MeetingMediaDecoder.Format(sampleRate: basic.mSampleRate, channels: Int(basic.mChannelsPerFrame))
        }
        let facts = MeetingMediaAssetFacts(
            kind: kind, isReadable: readable, isProtected: protected, audioTracks: tracks.count, durationMs: durationMs
        )
        return Opened(facts: facts, track: tracks.first, format: format)
    }

    /// The date the recording was made, from its own metadata (Voice Memos and the Camera write it).
    static func creationDate(_ asset: AVURLAsset) async -> Date? {
        guard let item = try? await asset.load(.creationDate) else { return nil }
        return try? await item.load(.dateValue)
    }
}

/// Reads a file's first sound track in steps, as 16 kHz mono turns written to `folder`. Used by one
/// task at a time; `read` runs off the main thread.
nonisolated final class MeetingMediaDecoder: @unchecked Sendable {
    struct Format: Equatable, Sendable {
        var sampleRate: Double
        var channels: Int

        /// What the reader is asked for: the file's own rate where the resampler takes it, and at most
        /// two channels, which it mixes to one.
        var normalized: Format {
            let rate = (StreamingAudioResampler.minSupportedSampleRate...StreamingAudioResampler.maxSupportedSampleRate)
                .contains(sampleRate) ? sampleRate : 48_000
            return Format(sampleRate: rate, channels: min(max(channels, 1), 2))
        }
    }

    struct Step {
        var turns: [MeetingRecorder.Turn]
        /// How far into the file reading has come.
        var readMs: Int
        var finished: Bool
    }

    /// A step returns after this much audio when no turn ended sooner, so cancellation and progress stay prompt.
    static let stepMs = 20_000
    /// About as much as the microphone tap hands the turn writer at a time.
    static let bufferFrames = 1_600

    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let resampler: StreamingAudioResampler
    private let writer: MeetingTurnWriter
    private let turns = TurnBox()
    private let format: Format
    private let monoFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: MeetingTurnDetector.sampleRate, channels: 1, interleaved: false
    )!
    private var pending: [Float] = []
    private var scratch: [Float] = []
    private var framesRead = 0
    private var finished = false

    init(asset: AVURLAsset, track: AVAssetTrack, format: Format, folder: URL) throws {
        self.format = format.normalized
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw MeetingMediaProblem.unreadable
        }
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: self.format.sampleRate,
            AVNumberOfChannelsKey: self.format.channels,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MeetingMediaProblem.unreadable }
        reader.add(output)
        resampler = try StreamingAudioResampler(
            inputSampleRate: self.format.sampleRate, inputChannels: AVAudioChannelCount(self.format.channels)
        )
        let box = turns
        writer = MeetingTurnWriter(folder: folder, clock: nil) { box.append($0) }
        guard reader.startReading() else { throw MeetingMediaProblem.unreadable }
    }

    func read() throws -> Step {
        let stepFrames = Int(format.sampleRate) * Self.stepMs / 1000
        let startFrames = framesRead
        while !finished, turns.isEmpty, framesRead - startFrames < stepFrames {
            guard let sample = output.copyNextSampleBuffer() else {
                guard reader.status == .completed else { throw MeetingMediaProblem.unreadable }
                try resampler.flushFloats { self.pending.append(contentsOf: $0) }
                feed(flush: true)
                writer.finish()
                finished = true
                break
            }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let count = length / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            if scratch.count < count { scratch = [Float](repeating: 0, count: count) }
            let status = scratch.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: raw.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { throw MeetingMediaProblem.unreadable }
            try scratch.withUnsafeBufferPointer { samples in
                try resampler.append(floats: UnsafeBufferPointer(rebasing: samples[0..<count])) { self.pending.append(contentsOf: $0) }
            }
            framesRead += count / format.channels
            feed(flush: false)
        }
        return Step(turns: turns.take(), readMs: Int(Double(framesRead) / format.sampleRate * 1000), finished: finished)
    }

    func cancel() {
        if reader.status == .reading { reader.cancelReading() }
    }

    /// Hands the turn writer the resampled audio in microphone-sized buffers.
    private func feed(flush: Bool) {
        var offset = 0
        while pending.count - offset >= Self.bufferFrames || (flush && offset < pending.count) {
            let frames = min(Self.bufferFrames, pending.count - offset)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(frames)),
                  let channel = buffer.floatChannelData?[0] else { break }
            pending.withUnsafeBufferPointer { source in
                channel.update(from: source.baseAddress! + offset, count: frames)
            }
            buffer.frameLength = AVAudioFrameCount(frames)
            writer.process(buffer)
            offset += frames
        }
        pending.removeFirst(offset)
    }
}

private nonisolated final class TurnBox: @unchecked Sendable {
    private let lock = NSLock()
    private var turns: [MeetingRecorder.Turn] = []

    var isEmpty: Bool { lock.withLock { turns.isEmpty } }

    func append(_ turn: MeetingRecorder.Turn) {
        lock.withLock { turns.append(turn) }
    }

    func take() -> [MeetingRecorder.Turn] {
        lock.withLock {
            defer { turns = [] }
            return turns
        }
    }
}
