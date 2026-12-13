import AVFAudio
import Foundation
import Observation
import UIKit

/// Records a meeting on this iPhone: Record, then chunks of microphone audio transcribed here
/// as they arrive (`MeetingPipeline`), then Stop, then the summary. Recording starts only when the
/// person presses Record. Audio is deleted as each chunk is transcribed and never kept.
@MainActor
@Observable
final class MeetingController {
    static let shared = MeetingController(dictation: .shared)

    enum Phase: Equatable {
        case idle
        /// Getting the speech model ready and the microphone's permission.
        case preparing(String)
        case recording
        /// Recording is over; the last chunks are being heard and the summary written.
        case finishing
    }

    /// A meeting this long ends by itself.
    static let maxDuration: TimeInterval = 6 * 3_600

    private(set) var phase = Phase.idle
    private(set) var meetings: [StoredMeeting] = []
    /// The meeting being recorded, with the lines heard so far.
    private(set) var current: StoredMeeting?
    private(set) var isInterrupted = false
    /// What went wrong, in words, for the person.
    var notice: String?

    @ObservationIgnored private let dictation: DictationController
    @ObservationIgnored private let store: MeetingStore
    @ObservationIgnored private let settings: MeetingsSettings
    @ObservationIgnored private let transcriber: any MeetingTranscribing
    @ObservationIgnored private let recorder = MeetingRecorder()
    @ObservationIgnored private let liveActivity = MeetingLiveActivity()
    @ObservationIgnored private var chunkContinuation: AsyncStream<MeetingRecorder.Chunk>.Continuation?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var limitTask: Task<Void, Never>?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var failedChunks = 0
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid

    /// Settings › Meetings: on by default. Recording still starts only on an explicit Record.
    var isEnabled: Bool {
        didSet { settings.isEnabled = isEnabled }
    }

    var recordingStartedAt: Date? { phase == .recording ? startedAt : nil }

    init(
        dictation: DictationController,
        store: MeetingStore = .standard,
        settings: MeetingsSettings = MeetingsSettings(),
        transcriber: (any MeetingTranscribing)? = nil
    ) {
        self.dictation = dictation
        self.store = store
        self.settings = settings
        isEnabled = settings.isEnabled
        self.transcriber = transcriber ?? LocalMeetingTranscriber(dictation: dictation)
        recorder.onInterruption = { [weak self] paused in
            guard let self else { return }
            isInterrupted = paused
            if phase == .recording { liveActivity.update(paused ? .paused : .recording, startedAt: startedAt) }
        }
        Task { [weak self] in
            await HushrelayMeetingCommandBus.shared.register(stop: { await self?.stop() })
        }
    }

    /// Once, when Hushrelay starts: a meeting cut short by Hushrelay ending keeps the lines it has, and
    /// audio a quit or a crash left behind is deleted.
    func recoverAtLaunch() {
        store.recoverInterrupted()
        Self.sweepAudio()
        meetings = store.all()
    }

    func load() {
        meetings = store.all()
    }

    // MARK: Record and Stop

    func start() async {
        guard phase == .idle, isEnabled else { return }
        notice = nil
        guard dictation.phase != .recording, !dictation.phase.isBusy else {
            notice = String(localized: "Finish the dictation first, then record the meeting.")
            return
        }
        phase = .preparing(String(localized: "Allow the microphone"))
        guard await granted() else {
            phase = .idle
            notice = String(localized: "Hushrelay needs the microphone to record a meeting. Allow it in iOS Settings.")
            return
        }
        phase = .preparing(String(localized: "Getting speech recognition ready"))
        do {
            try await transcriber.prepare { [weak self] detail in
                Task { @MainActor in
                    if case .preparing = self?.phase { self?.phase = .preparing(detail) }
                }
            }
        } catch {
            phase = .idle
            notice = UserFacingError.message(for: error, context: .model)
            return
        }

        // The keyboard's warm session holds the microphone: a meeting takes it.
        dictation.endWarmSession()
        let now = Date()
        let zone = TimeZone.current
        let start = HushrelayMeetingStart(
            utcMs: Int(now.timeIntervalSince1970 * 1000),
            offsetSeconds: zone.secondsFromGMT(for: now),
            timeZone: zone.identifier
        )
        var meeting = HushrelayMeeting(id: UUID().uuidString.lowercased(), start: start, durationMs: 0)
        meeting.title = MeetingTitle.make(start: start)
        meeting.device = MeetingDevice.current()
        meeting.cleanup = .rules
        let stored = StoredMeeting(meeting: meeting, status: .recording)

        let (stream, continuation) = AsyncStream.makeStream(of: MeetingRecorder.Chunk.self)
        do {
            try recorder.start(folder: Self.audioFolder(for: stored.id), startedAt: now) { continuation.yield($0) }
        } catch {
            continuation.finish()
            phase = .idle
            notice = UserFacingError.message(for: error, context: .microphone)
            return
        }
        try? store.save(stored)
        current = stored
        startedAt = now
        failedChunks = 0
        isInterrupted = false
        chunkContinuation = continuation
        phase = .recording
        liveActivity.start(at: now)
        worker = Task { [weak self] in
            for await chunk in stream { await self?.hear(chunk) }
        }
        limitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.maxDuration))
            guard !Task.isCancelled else { return }
            await self?.stop()
        }
    }

    func stop() async {
        guard phase == .recording, let started = current else { return }
        phase = .finishing
        limitTask?.cancel()
        limitTask = nil
        beginBackgroundTask()
        recorder.stop()
        chunkContinuation?.finish()
        chunkContinuation = nil
        let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        liveActivity.update(.summarizing, startedAt: startedAt)
        await worker?.value
        worker = nil

        var stored = current ?? started
        stored.status = .processing
        try? store.save(stored)
        let finished = await Self.finish(stored, durationMs: durationMs, language: transcriber.languageIdentifier)
        try? store.save(finished)
        if failedChunks > 0 {
            notice = String(localized: "Some of the audio couldn't be transcribed, so the transcript has gaps.")
        }
        current = nil
        meetings = store.all()
        phase = .idle
        await liveActivity.finish(startedAt: startedAt)
        endBackgroundTask()
    }

    /// Writes the summary again for a meeting that has none, with this iPhone's own model.
    func summarizeAgain(_ id: String) async {
        guard phase == .idle, let stored = meetings.first(where: { $0.id == id }) else { return }
        phase = .finishing
        let finished = await Self.finish(stored, durationMs: nil, language: transcriber.languageIdentifier)
        try? store.save(finished)
        meetings = store.all()
        phase = .idle
    }

    func delete(_ id: String) {
        store.delete(id: id)
        meetings = store.all()
    }

    // MARK: Hearing

    private func hear(_ chunk: MeetingRecorder.Chunk) async {
        defer { try? FileManager.default.removeItem(at: chunk.url) }
        do {
            guard let heard = try await transcriber.transcribe(chunk.url),
                  let segment = MeetingPipeline.segment(
                      startMs: chunk.startMs, endMs: chunk.endMs, heard: heard, language: transcriber.languageIdentifier
                  ), var stored = current else { return }
            stored.meeting.segments.append(segment)
            current = stored
            try? store.save(stored)
        } catch {
            failedChunks += 1
        }
    }

    private static func finish(_ stored: StoredMeeting, durationMs: Int?, language: String) async -> StoredMeeting {
        await MeetingPipeline.finish(
            stored,
            durationMs: durationMs,
            generator: MeetingSummaryAvailability.generator(language: language),
            unavailableReason: MeetingSummaryAvailability.unavailableReason(language: language)
        )
    }

    // MARK: Environment

    private func granted() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: true
        case .denied: false
        default: await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
        }
    }

    private func beginBackgroundTask() {
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask(withName: "Hushrelay meeting summary") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    /// Chunks wait here, in the temporary folder, only until they are heard.
    private static var audioRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("HushrelayMeetingAudio", isDirectory: true)
    }

    private static func audioFolder(for id: String) -> URL {
        audioRoot.appendingPathComponent(id, isDirectory: true)
    }

    /// Audio a quit or a crash left behind is deleted when Hushrelay starts.
    private static func sweepAudio() {
        try? FileManager.default.removeItem(at: audioRoot)
    }
}
