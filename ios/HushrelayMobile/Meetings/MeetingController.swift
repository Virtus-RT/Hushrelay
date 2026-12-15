import AVFAudio
import Foundation
import Observation
import os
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

    private(set) var phase = Phase.idle {
        didSet { publishWidget() }
    }
    private(set) var meetings: [StoredMeeting] = [] {
        didSet { publishWidget() }
    }
    /// The meeting being recorded, with the lines heard so far.
    private(set) var current: StoredMeeting?
    /// Why the meeting being recorded is paused, by hand or by a call; the microphone runs when neither.
    private(set) var pause = MeetingPauseState()
    /// The meeting's clock as of its last pause or resume, for the timer.
    private(set) var clock: MeetingClock?
    /// Turns recorded and not yet transcribed: the live transcript is catching up while above zero.
    private(set) var waitingTurns = 0
    /// Labs › Pause meetings and Labs › Live transcript, read when Record was pressed.
    private(set) var canPause = false
    private(set) var showsLiveTranscript = false
    /// Live chapters, decisions and next steps while recording (Labs › Live meeting notes); nil when off.
    private(set) var live: MeetingLiveNotes?
    /// The meeting whose summary is being written now, and how far along it is (0 to 1).
    private(set) var summarizingID: String?
    private(set) var summaryProgress = 0.0
    /// The meeting whose summary was to be written again and wasn't, so the one it had was kept.
    private(set) var summaryKeptID: String?
    /// Summaries still to write, written one at a time.
    @ObservationIgnored private let summaryQueue = MeetingSummaryQueue()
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
    /// The meeting's speech engine, which file imports share (`MeetingMediaImporter`).
    @ObservationIgnored let transcriber: any MeetingTranscribing
    @ObservationIgnored private let recorder = MeetingRecorder()
    @ObservationIgnored private let calendar = MeetingCalendar()
    @ObservationIgnored private let liveActivity = MeetingLiveActivity()
    @ObservationIgnored private var turnContinuation: AsyncStream<MeetingRecorder.Turn>.Continuation?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var limitTask: Task<Void, Never>?
    @ObservationIgnored private var sharedClock = MeetingSharedClock(startedAt: Date())
    @ObservationIgnored private var emittedTurns = OSAllocatedUnfairLock(initialState: 0)
    @ObservationIgnored private var heardTurns = 0
    @ObservationIgnored private var failedTurns = 0
    @ObservationIgnored private var transcriptTime: BackgroundTime?
    /// Held while a paused meeting still has turns to hear: no audio session keeps Hushrelay running
    /// then, and iOS would suspend it with their audio still on disk.
    @ObservationIgnored private var pausedTranscriptTime: BackgroundTime?

    /// Settings › Meetings: on by default. Recording still starts only on an explicit Record.
    var isEnabled: Bool {
        didSet { settings.isEnabled = isEnabled }
    }

    /// Settings › Meetings › Use Calendar: off by default (`setUsesCalendar`).
    private(set) var usesCalendar: Bool

    /// A call or another app has the microphone for now.
    var isInterrupted: Bool { pause.interrupted }

    /// Whether a file import may use the speech model now: dictation and a meeting come first.
    var speechModelIsFree: Bool {
        phase == .idle && dictation.phase != .recording && !dictation.phase.isBusy
    }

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
        recorder.onInterruption = { [weak self] interruption in
            switch interruption {
            case .began: self?.apply(.interruptionBegan)
            case .ended(let shouldResume): self?.apply(.interruptionEnded(shouldResume: shouldResume))
            }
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
        // This process records nothing yet: an activity left by one that ended is stale.
        Task { await HushrelayMeetingActivityEnder.endAll() }
        load()
    }

    func load() {
        meetings = store.all()
        undoableImport = MeetingImport(store: store).undoable
    }

    func handle(_ command: HushrelayMeetingCommand) async {
        switch command {
        case .start: await start()
        case .stop:
            // No meeting is being recorded in this process (it was relaunched, or ended already):
            // Stop still clears the Live Activity a dead recording left on the Lock Screen.
            if phase == .recording { await stop() } else if phase == .idle { await HushrelayMeetingActivityEnder.endAll() }
        case .toggle: if phase == .recording { await stop() } else { await start() }
        case .bookmark: bookmark()
        case .pause: pauseByHand()
        case .resume: resumeByHand()
        case .togglePause: if pause.isPaused { resumeByHand() } else { pauseByHand() }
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
        let clock = MeetingSharedClock(startedAt: now)
        let emitted = OSAllocatedUnfairLock(initialState: 0)
        do {
            try recorder.start(
                folder: Self.audioFolder(for: stored.id),
                clock: clock,
                detector: speakers ? .speakers : MeetingTurnDetector()
            ) { [weak self] turn in
                emitted.withLock { $0 += 1 }
                continuation.yield(turn)
                Task { @MainActor in self?.countWaitingTurns() }
            }
        } catch {
            continuation.finish()
            phase = .idle
            notice = UserFacingError.message(for: error, context: .microphone)
            return
        }
        try? store.save(stored)
        current = stored
        sharedClock = clock
        self.clock = clock.value
        emittedTurns = emitted
        heardTurns = 0
        waitingTurns = 0
        failedTurns = 0
        pause = MeetingPauseState()
        canPause = labs.pause
        showsLiveTranscript = labs.liveTranscript
        inputName = recorder.inputName
        turnContinuation = continuation
        diarizer = speakers ? MeetingDiarizer() : nil
        embedder = speakers ? SpectralVoiceEmbedder() : nil
        startLiveNotes()
        phase = .recording
        liveActivity.start(clock: clock.value, canPause: canPause)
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
        stored.moments.append(MeetingMoment(atMs: sharedClock.elapsedMs()))
        current = stored
        try? store.save(stored)
        updateActivity(pause.isPaused ? .paused : .recording)
    }

    // MARK: Pause and Resume

    /// Stops the microphone until Resume (Labs › Pause meetings). Nothing is heard while paused.
    func pauseByHand() {
        guard phase == .recording else { return }
        guard canPause else {
            notice = String(localized: "Turn on Pause meetings in Settings › Labs to pause a meeting.")
            return
        }
        apply(.pause)
    }

    func resumeByHand() {
        guard phase == .recording, canPause else { return }
        apply(.resume)
    }

    /// Every pause and resume, by hand or by a call, goes through `MeetingPauseState`.
    private func apply(_ event: MeetingPauseState.Event) {
        guard phase == .recording else { return }
        switch pause.apply(event) {
        case .none:
            break
        case .stopMicrophone:
            recorder.pause(releasingSession: event == .pause)
            countWaitingTurns()
            if waitingTurns > 0 {
                pausedTranscriptTime?.end()
                pausedTranscriptTime = BackgroundTime("Hushrelay meeting transcript")
            }
        case .startMicrophone:
            do {
                try recorder.resume()
                inputName = recorder.inputName
                endPausedTranscriptTime()
            } catch {
                _ = pause.apply(.resumeFailed)
                if event == .resume {
                    notice = String(localized: "A call or another app still has the microphone. Resume when it's free.")
                }
            }
        }
        // Without Labs › Pause meetings the clock keeps running through a call, as it always has.
        if canPause, pause.isPaused { sharedClock.pause() } else { sharedClock.resume() }
        clock = sharedClock.value
        updateActivity(pause.isPaused ? .paused : .recording)
        publishWidget()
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
        endPausedTranscriptTime()
        recorder.stop()
        turnContinuation?.finish()
        turnContinuation = nil
        let durationMs = sharedClock.elapsedMs()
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
        save(ended)
        MeetingLastTranscript.mark(ended.id)
        if failedTurns > 0 {
            notice = String(localized: "Some of the audio couldn't be transcribed, so the transcript has gaps.")
        } else if ended.meeting.segments.isEmpty, durationMs > 30_000 {
            notice = String(localized: "Hushrelay heard no speech. Put the iPhone closer to the people speaking.")
        }
        current = nil
        inputName = nil
        pause = MeetingPauseState()
        waitingTurns = 0
        let countsFrom = sharedClock.value.countsFrom
        clock = nil
        meetings = store.all()
        phase = .idle
        await liveActivity.finish(startedAt: countsFrom, summaryQueued: !inFront)
        transcriptTime?.end()
        transcriptTime = nil
        if inFront { await summarizeQueued() }
    }

    // MARK: Summaries

    /// Writes every summary still to write, oldest first, while Hushrelay is in front. Stops at
    /// the first one the model can't do now; the rest stay queued.
    /// Asked while another summary is being written (an import finishing then), they are written once
    /// it is done.
    func summarizeQueued() async {
        guard UIApplication.shared.applicationState == .active else { return }
        let template = MeetingTemplateDefault.automatic()
        await summaryQueue.drain(busy: summarizingID != nil, meetings: { [store] in store.all() }) { stored in
            await self.summarize(stored, template: template)
        }
    }

    /// Writes the summary again with this iPhone's own model: for a meeting that has none, or with
    /// another template (Labs › Summary templates); nil uses the default template. The summary it had
    /// stays until the new one is written.
    func summarizeAgain(_ id: String, template: MeetingTemplate? = nil) async {
        guard summarizingID == nil, let stored = meetings.first(where: { $0.id == id }) else { return }
        await summarize(stored, template: template ?? MeetingTemplateDefault.automatic())
        if summaryQueue.waiting { await summarizeQueued() }
    }

    /// false when the model couldn't answer now or the time ran out: the meeting stays queued. A meeting
    /// whose transcript changed while its summary was written is written again once, from what it is now.
    @discardableResult
    private func summarize(_ stored: StoredMeeting, template: MeetingTemplate = .general, again: Bool = true) async -> Bool {
        summarizingID = stored.id
        summaryProgress = 0
        summaryKeptID = nil
        defer { summarizingID = nil }
        // Without a summary, any chapters are the live ones (with one, the chapters stay as they are).
        let liveChapters = stored.meeting.summary == nil ? stored.meeting.chapters : []
        let templateName = labs.templates ? template.fileName : nil
        guard let generator = MeetingSummaryAvailability.generator(
            language: stored.language, people: stored.people, template: template
        ) else {
            // No model on this iPhone: the meeting is a transcript, and says why, at once.
            let reason = MeetingSummaryAvailability.unavailableReason(language: stored.language)
            if let finished = await MeetingPipeline.summarize(
                stored, generator: nil, unavailableReason: reason, liveChapters: liveChapters
            ) {
                save(finished)
            } else if stored.meeting.summary != nil {
                summaryKeptID = stored.id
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
                templateName: templateName,
                progress: { [weak self] fraction in
                    progress(fraction)
                    Task { @MainActor in self?.summaryProgress = fraction }
                }
            )
            guard let finished else { return }
            // The meeting may have been undone, replaced or deleted while its summary was written; tags,
            // bookmark labels and voice names changed meanwhile are kept with it.
            let latest = store.all().first(where: { $0.id == stored.id })
            guard let kept = MeetingPipeline.keep(finished, from: stored, in: latest) else {
                outcome.changed = latest.map { $0.status == .queued } ?? false
                outcome.gone = latest == nil
                return
            }
            save(kept)
            outcome.done = true
        }
        meetings = store.all()
        if outcome.changed, again, let latest = meetings.first(where: { $0.id == stored.id }) {
            return await summarize(latest, template: template, again: false)
        }
        if !outcome.done, stored.meeting.summary != nil { summaryKeptID = stored.id }
        // Nothing is left to write for a meeting that is gone, so the next one is written.
        return outcome.done || outcome.gone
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

    /// Labs › Tags and bookmark labels: a meeting's tags, by the desktop's rules.
    func setTags(_ tags: [String], in id: String) {
        update(id) { $0.meeting.tags = HushrelayMeetingTags.normalize(tags) }
    }

    /// Labs › Tags and bookmark labels: bookmark `index`'s label, at most 120 characters; empty removes it.
    func setLabel(_ label: String, moment index: Int, in id: String) {
        update(id) { stored in
            guard stored.moments.indices.contains(index) else { return }
            stored.moments[index].text = MeetingMoments.label(label)
        }
    }

    private func update(_ id: String, _ change: (inout StoredMeeting) -> Void) {
        if var stored = current, stored.id == id {
            change(&stored)
            current = stored
            save(stored)
        } else if var stored = meetings.first(where: { $0.id == id }) {
            change(&stored)
            save(stored)
            meetings = store.all()
        }
    }

    /// Saves a meeting, and with Labs › Save Markdown to a folder writes a finished one there too.
    private func save(_ stored: StoredMeeting) {
        try? store.save(stored)
        MeetingAutoExport().write(stored)
    }

    // MARK: Hearing

    private func hear(_ turn: MeetingRecorder.Turn) async {
        defer {
            try? FileManager.default.removeItem(at: turn.url)
            heardTurns += 1
            countWaitingTurns()
        }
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

    private func countWaitingTurns() {
        waitingTurns = max(0, emittedTurns.withLock { $0 } - heardTurns)
        if waitingTurns == 0 { endPausedTranscriptTime() }
    }

    private func endPausedTranscriptTime() {
        pausedTranscriptTime?.end()
        pausedTranscriptTime = nil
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
            timelineMs: { [weak self] in self?.sharedClock.elapsedMs() ?? 0 },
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
        liveActivity.update(stage, clock: sharedClock.value, moments: current?.moments.count ?? 0, canPause: canPause)
    }

    /// The meeting widget's snapshot, written to the App Group when it changes.
    func publishWidget() {
        MeetingWidgetSync.publish(MeetingWidgetSync.snapshot(
            labs: labs, isRecording: phase == .recording, clock: clock, meetings: meetings
        ))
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
    static var audioRoot: URL {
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
    /// The meeting's transcript changed while its summary was written, and it still waits for one.
    var changed = false
    /// The meeting was undone or deleted while its summary was written.
    var gone = false
}
