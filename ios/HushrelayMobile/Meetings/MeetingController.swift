import AVFAudio
import Foundation
import Observation
import UIKit

/// Records a meeting on this iPhone: Record, then turns of microphone audio transcribed here as
/// they arrive (`MeetingPipeline`), then Stop, then the summary. Recording starts only when the
/// person presses Record (in Hushrelay, a shortcut, the Action Button or Control Center). Audio
/// is deleted as each turn is transcribed and never kept. The summary is written while Hushrelay
/// is in front: a meeting stopped from the Lock Screen waits, `queued`, until it is opened.
@MainActor
@Observable
final class MeetingController {
    static let shared = MeetingController(dictation: .shared)

    enum Phase: Equatable {
        case idle
        /// Getting the speech model ready and the microphone's permission.
        case preparing(String)
        case recording
        /// Recording is over; the last turns are being heard.
        case finishing
    }

    /// A meeting this long ends by itself.
    static let maxDuration: TimeInterval = 6 * 3_600

    private(set) var phase = Phase.idle
    private(set) var meetings: [StoredMeeting] = []
    /// The meeting being recorded, with the lines heard so far.
    private(set) var current: StoredMeeting?
    private(set) var isInterrupted = false
    /// Live chapters, decisions and next steps while recording (Labs › Live meeting notes); nil when off.
    private(set) var live: MeetingLiveNotes?
    /// The meeting whose summary is being written now, and how far along it is (0 to 1).
    private(set) var summarizingID: String?
    private(set) var summaryProgress = 0.0
    /// The microphone in use while recording, as iOS names it.
    private(set) var inputName: String?
    /// The meeting the last file added, while Undo can still take it back out.
    private(set) var undoableImport: StoredMeeting?
    /// What went wrong, in words, for the person.
    var notice: String?

    @ObservationIgnored private let dictation: DictationController
    @ObservationIgnored let store: MeetingStore
    @ObservationIgnored private let settings: MeetingsSettings
    @ObservationIgnored private let calendarSettings: MeetingCalendarSettings
    @ObservationIgnored private let labs: MeetingLabs
    /// Labs › Speakers in meetings, for the meeting being recorded: voice prints in RAM only.
    @ObservationIgnored private var diarizer: MeetingDiarizer?
    @ObservationIgnored private var embedder: (any MeetingVoiceEmbedding)?
    @ObservationIgnored private var liveRunner: MeetingLiveRunner?
    @ObservationIgnored private let transcriber: any MeetingTranscribing
    @ObservationIgnored private let recorder = MeetingRecorder()
    @ObservationIgnored private let calendar = MeetingCalendar()
    @ObservationIgnored private let liveActivity = MeetingLiveActivity()
    @ObservationIgnored private var turnContinuation: AsyncStream<MeetingRecorder.Turn>.Continuation?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var limitTask: Task<Void, Never>?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var failedTurns = 0
    @ObservationIgnored private var transcriptTime: BackgroundTime?

    /// Settings › Meetings: on by default. Recording still starts only on an explicit Record.
    var isEnabled: Bool {
        didSet { settings.isEnabled = isEnabled }
    }

    /// Settings › Meetings › Use Calendar: off by default (`setUsesCalendar`).
    private(set) var usesCalendar: Bool

    var recordingStartedAt: Date? { phase == .recording ? startedAt : nil }

    init(
        dictation: DictationController,
        store: MeetingStore = .standard,
        settings: MeetingsSettings = MeetingsSettings(),
        calendarSettings: MeetingCalendarSettings = MeetingCalendarSettings(),
        labs: MeetingLabs = MeetingLabs(),
        transcriber: (any MeetingTranscribing)? = nil
    ) {
        self.dictation = dictation
        self.store = store
        self.settings = settings
        self.calendarSettings = calendarSettings
        self.labs = labs
        isEnabled = settings.isEnabled
        usesCalendar = calendarSettings.isEnabled
        self.transcriber = transcriber ?? LocalMeetingTranscriber(dictation: dictation)
        recorder.onInterruption = { [weak self] paused in
            guard let self else { return }
            isInterrupted = paused
            if phase == .recording { updateActivity(paused ? .paused : .recording) }
        }
        Task { [weak self] in
            await HushrelayMeetingCommandBus.shared.register { command in await self?.handle(command) }
        }
    }

    /// Once, when Hushrelay starts: a meeting cut short by Hushrelay ending keeps the lines it has, and
    /// audio a quit or a crash left behind is deleted. A summary still to write stays queued.
    func recoverAtLaunch() {
        store.recoverInterrupted()
        Self.sweepAudio()
        load()
    }

    func load() {
        meetings = store.all()
        undoableImport = MeetingImport(store: store).undoable
    }

    func handle(_ command: HushrelayMeetingCommand) async {
        switch command {
        case .start: await start()
        case .stop: await stop()
        case .toggle: if phase == .recording { await stop() } else { await start() }
        case .bookmark: bookmark()
        }
    }

    /// Turning Use Calendar on asks for calendar access first; without it the switch stays off.
    func setUsesCalendar(_ on: Bool) async {
        if on, !(await calendar.requestAccess()) {
            notice = String(localized: "Hushrelay needs full access to your calendars to name meetings after events. Allow it in iOS Settings.")
            usesCalendar = false
            calendarSettings.isEnabled = false
            return
        }
        usesCalendar = on
        calendarSettings.isEnabled = on
    }

    // MARK: Record, Bookmark and Stop

    func start() async {
        guard phase == .idle else { return }
        guard isEnabled else {
            notice = String(localized: "Meetings is off. Turn it on in Hushrelay to record a meeting.")
            return
        }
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
        var stored = StoredMeeting(meeting: Self.newMeeting(at: now), status: .recording)
        stored.language = transcriber.languageIdentifier
        if usesCalendar, let event = calendar.currentEvent(now: now) {
            if let title = MeetingCalendarMatch.title(event.title) { stored.meeting.title = title }
            stored.people = MeetingCalendarMatch.firstNames(event.invitees)
        }

        let speakers = labs.speakers
        let (stream, continuation) = AsyncStream.makeStream(of: MeetingRecorder.Turn.self)
        do {
            try recorder.start(
                folder: Self.audioFolder(for: stored.id),
                startedAt: now,
                detector: speakers ? .speakers : MeetingTurnDetector()
            ) { continuation.yield($0) }
        } catch {
            continuation.finish()
            phase = .idle
            notice = UserFacingError.message(for: error, context: .microphone)
            return
        }
        try? store.save(stored)
        current = stored
        startedAt = now
        failedTurns = 0
        isInterrupted = false
        inputName = recorder.inputName
        turnContinuation = continuation
        diarizer = speakers ? MeetingDiarizer() : nil
        embedder = speakers ? SpectralVoiceEmbedder() : nil
        startLiveNotes()
        phase = .recording
        liveActivity.start(at: now)
        worker = Task { [weak self] in
            for await turn in stream { await self?.hear(turn) }
        }
        limitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.maxDuration))
            guard !Task.isCancelled else { return }
            await self?.stop()
        }
    }

    /// Marks this moment of the meeting being recorded.
    func bookmark() {
        guard phase == .recording, var stored = current, stored.moments.count < MeetingMoments.limit else { return }
        stored.moments.append(MeetingMoment(atMs: Int(Date().timeIntervalSince(startedAt) * 1000)))
        current = stored
        try? store.save(stored)
        updateActivity(isInterrupted ? .paused : .recording)
    }

    func stop() async {
        guard phase == .recording, let started = current else { return }
        // Stop from the Lock Screen, the Dynamic Island or a control runs with Hushrelay in the
        // background, where there is no time for the summary: it waits until Hushrelay is opened.
        let inFront = UIApplication.shared.applicationState == .active
        phase = .finishing
        limitTask?.cancel()
        limitTask = nil
        // The last turns are heard under the background time iOS gives any app, so Stop from the
        // Lock Screen has time to hear them. If iOS ends Hushrelay first, the lines already heard are kept.
        transcriptTime = BackgroundTime("Hushrelay meeting transcript")
        recorder.stop()
        turnContinuation?.finish()
        turnContinuation = nil
        let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        updateActivity(.summarizing)
        await worker?.value
        worker = nil
        let liveChapters = liveRunner?.stop() ?? []
        liveRunner = nil
        live = nil

        var stored = current ?? started
        // Every line labelled again from all of the meeting's voice prints, then every print zeroed,
        // off the main thread: the last line has been heard, so nothing else touches the diarizer.
        if let diarizer {
            self.diarizer = nil
            let result = await Task.detached(priority: .userInitiated) { diarizer.finish() }.value
            MeetingVoices.apply(result, to: &stored)
        }
        embedder = nil
        // The live chapters wait with the transcript for its summary, which keeps two or more of them.
        stored.meeting.chapters = liveChapters
        let ended = MeetingPipeline.endTranscript(stored, durationMs: durationMs)
        try? store.save(ended)
        if failedTurns > 0 {
            notice = String(localized: "Some of the audio couldn't be transcribed, so the transcript has gaps.")
        } else if ended.meeting.segments.isEmpty, durationMs > 30_000 {
            notice = String(localized: "Hushrelay heard no speech. Put the iPhone closer to the people speaking.")
        }
        current = nil
        inputName = nil
        meetings = store.all()
        phase = .idle
        await liveActivity.finish(startedAt: startedAt, summaryQueued: !inFront)
        transcriptTime?.end()
        transcriptTime = nil
        if inFront { await summarizeQueued() }
    }

    // MARK: Summaries

    /// Writes every summary still to write, oldest first, while Hushrelay is in front. Stops at
    /// the first one the model can't do now; the rest stay queued.
    func summarizeQueued() async {
        guard summarizingID == nil, UIApplication.shared.applicationState == .active else { return }
        let queued = store.all().filter { $0.status == .queued }.sorted { $0.meeting.start.utcMs < $1.meeting.start.utcMs }
        for stored in queued {
            guard await summarize(stored) else { break }
        }
    }

    /// Writes the summary again for a meeting that has none, with this iPhone's own model.
    func summarizeAgain(_ id: String) async {
        guard summarizingID == nil, let stored = meetings.first(where: { $0.id == id }) else { return }
        await summarize(stored)
    }

    /// false when the model couldn't answer now or the time ran out: the meeting stays queued.
    @discardableResult
    private func summarize(_ stored: StoredMeeting) async -> Bool {
        summarizingID = stored.id
        summaryProgress = 0
        defer { summarizingID = nil }
        // Without a summary, any chapters are the live ones (a summary's own are written again).
        let liveChapters = stored.meeting.summary == nil ? stored.meeting.chapters : []
        guard let generator = MeetingSummaryAvailability.generator(language: stored.language, people: stored.people) else {
            // No model on this iPhone: the meeting is a transcript, and says why, at once.
            let reason = MeetingSummaryAvailability.unavailableReason(language: stored.language)
            if let finished = await MeetingPipeline.summarize(
                stored, generator: nil, unavailableReason: reason, liveChapters: liveChapters
            ) {
                try? store.save(finished)
            }
            meetings = store.all()
            return true
        }
        let outcome = SummaryOutcome()
        await MeetingSummaryRun.run { [weak self] progress in
            guard let self else { return }
            let finished = await MeetingPipeline.summarize(
                stored,
                generator: generator,
                unavailableReason: nil,
                liveChapters: liveChapters,
                progress: { [weak self] fraction in
                    progress(fraction)
                    Task { @MainActor in self?.summaryProgress = fraction }
                }
            )
            // The meeting may have been undone, replaced or deleted while its summary was written.
            guard let finished, store.all().first(where: { $0.id == stored.id }) == stored else { return }
            try? store.save(finished)
            outcome.done = true
        }
        meetings = store.all()
        return outcome.done
    }

    func delete(_ id: String) {
        store.delete(id: id)
        MeetingImport(store: store).forget(id)
        load()
    }

    // MARK: Meeting files

    /// Adds a meeting read from a file, after the review sheet's Add.
    func addImported(_ file: HushrelayMeetingFile, replace: Bool) -> MeetingImport.Outcome {
        let outcome = MeetingImport(store: store).add(file, replace: replace)
        load()
        return outcome
    }

    /// Takes the last added meeting back out, and puts back one it replaced.
    @discardableResult
    func undoImport() -> Bool {
        let undone = MeetingImport(store: store).undo()
        load()
        return undone
    }

    // MARK: Speakers

    /// "This is me" on voice `voiceID` of meeting `id`; nil means nobody.
    func markRecorder(_ voiceID: String?, in id: String) {
        update(id) { MeetingVoices.markRecorder(voiceID, in: &$0) }
    }

    /// Names a voice; false when the name is one of Hushrelay's own labels or has nothing usable.
    @discardableResult
    func rename(_ voiceID: String, in id: String, to name: String) -> Bool {
        var renamed = false
        update(id) { renamed = MeetingVoices.rename(voiceID, to: name, in: &$0) }
        return renamed
    }

    private func update(_ id: String, _ change: (inout StoredMeeting) -> Void) {
        if var stored = current, stored.id == id {
            change(&stored)
            current = stored
            try? store.save(stored)
        } else if var stored = meetings.first(where: { $0.id == id }) {
            change(&stored)
            try? store.save(stored)
            meetings = store.all()
        }
    }

    // MARK: Hearing

    private func hear(_ turn: MeetingRecorder.Turn) async {
        defer { try? FileManager.default.removeItem(at: turn.url) }
        // Voice prints are taken while the turn's audio still exists, and kept only in RAM.
        let prints = await voicePrints(turn.url)
        var kept = false
        defer { if !kept { prints.forEach { $0.zeroize() } } }
        do {
            guard let heard = try await transcriber.transcribe(turn.url, vocabulary: current?.people ?? []),
                  var stored = current else { return }
            let lines = MeetingPipeline.segments(
                turnStartMs: turn.startMs, turnEndMs: turn.endMs, heard: heard, language: transcriber.languageIdentifier
            )
            guard let first = lines.first, let last = lines.last else { return }
            let added = stored.meeting.segments.count..<(stored.meeting.segments.count + lines.count)
            stored.meeting.segments += lines
            if let diarizer {
                let voice = diarizer.add(segments: added, startMs: first.startMs, endMs: last.endMs, prints: prints)
                kept = true
                for index in added { MeetingVoices.applyLive(voice, segment: index, to: &stored) }
            }
            current = stored
            try? store.save(stored)
            liveRunner?.consider()
        } catch {
            failedTurns += 1
        }
    }

    private func voicePrints(_ url: URL) async -> [MeetingVoicePrint] {
        guard diarizer != nil, let embedder else { return [] }
        return await Task.detached(priority: .utility) { MeetingChunkSamples.prints(url, embedder: embedder) }.value
    }

    // MARK: Live notes

    private func startLiveNotes() {
        guard labs.liveNotes else { return }
        let language = transcriber.languageIdentifier
        let runner = MeetingLiveRunner(
            generator: MeetingSummaryAvailability.generator(language: language, people: current?.people ?? []),
            unavailableReason: MeetingSummaryAvailability.unavailableReason(language: language),
            lines: { [weak self] in
                (self?.current?.meeting.segments ?? []).map {
                    MeetingLine(startMs: $0.startMs, text: $0.cleaned.isEmpty ? $0.text : $0.cleaned)
                }
            },
            timelineMs: { [weak self] in
                guard let self else { return 0 }
                return Int(Date().timeIntervalSince(startedAt) * 1000)
            },
            changed: { [weak self] notes in self?.liveChanged(notes) }
        )
        liveRunner = runner
        runner.start()
    }

    /// Live chapters are kept with the meeting as they confirm, so a meeting cut short keeps them.
    private func liveChanged(_ notes: MeetingLiveNotes) {
        live = notes
        guard var stored = current, stored.meeting.chapters != notes.chapters.chapters else { return }
        stored.meeting.chapters = notes.chapters.chapters
        current = stored
        try? store.save(stored)
    }

    // MARK: Environment

    private static func newMeeting(at now: Date) -> HushrelayMeeting {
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
        return meeting
    }

    private func updateActivity(_ stage: HushrelayMeetingActivityAttributes.Stage) {
        liveActivity.update(stage, startedAt: startedAt, moments: current?.moments.count ?? 0)
    }

    private func granted() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: true
        case .denied: false
        default: await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
        }
    }

    /// Turns wait here, in the temporary folder, only until they are heard.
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

@MainActor
private final class SummaryOutcome {
    var done = false
}
