import AVFoundation
import Foundation
import Observation
import UIKit

/// The files waiting to be transcribed, oldest first, each once.
nonisolated struct MeetingMediaQueue: Equatable, Sendable {
    nonisolated enum Origin: Equatable, Sendable {
        /// Picked in Files (`fileImporter`): read in place under its security scope.
        case picked
        /// Handed over through the App Group (share sheet, a shortcut, Open in Hushrelay).
        case staged(String)
    }

    nonisolated struct Entry: Equatable, Identifiable, Sendable {
        var url: URL
        var name: String
        var kind: MeetingMediaKind
        var origin: Origin

        /// The same file picked twice, or the same hand-off seen twice, is one entry.
        var id: String {
            switch origin {
            case .picked: "picked:" + url.standardizedFileURL.path
            case .staged(let id): "staged:" + id
            }
        }
    }

    /// At most this many wait at once.
    static let limit = 50

    private(set) var entries: [Entry] = []

    var next: Entry? { entries.first }
    var isEmpty: Bool { entries.isEmpty }
    var count: Int { entries.count }

    /// Adds what isn't waiting already, in order; returns how many were left out for the limit.
    @discardableResult
    mutating func add(_ new: [Entry]) -> Int {
        var left = 0
        for entry in new where !entries.contains(where: { $0.id == entry.id }) {
            guard entries.count < Self.limit else {
                left += 1
                continue
            }
            entries.append(entry)
        }
        return left
    }

    mutating func remove(_ id: String) {
        entries.removeAll { $0.id == id }
    }

    mutating func removeAll() {
        entries = []
    }
}

/// Labs › Import audio and video: transcribes audio and video files into meetings on this iPhone,
/// one at a time and behind dictation and a meeting being recorded (one speech model, one owner).
/// Files picked in Files are read where they are; files handed over by the share extension, a
/// shortcut or Open in Hushrelay wait in the App Group (`MeetingMediaHandoff`) and are deleted once
/// transcribed or refused. Sound is never kept: each turn is deleted as soon as it is heard. The
/// work runs while Hushrelay is in front and continues in the background as a continued-processing
/// task on iOS 26 (`MeetingSummaryRun`).
@MainActor
@Observable
final class MeetingMediaImporter {
    static let shared = MeetingMediaImporter(controller: .shared)

    /// What the review sheet shows before anything is transcribed.
    struct Review: Identifiable {
        let id = UUID()
        var entries: [MeetingMediaQueue.Entry]
        /// Copies iOS made for Open in Hushrelay: taken into the hand-off on Transcribe, deleted on Cancel.
        var openedCopies: [URL] = []
    }

    private(set) var queue = MeetingMediaQueue()
    private(set) var current: MeetingMediaQueue.Entry?
    /// How far the current file is, 0 to 1.
    private(set) var progress = 0.0
    /// What went wrong in this run, one line per file: its name and why.
    private(set) var problems: [String] = []
    var isEnabled: Bool {
        didSet {
            settings.isEnabled = isEnabled
            if !isEnabled { stopAll() }
        }
    }

    var isRunning: Bool { runTask != nil }

    @ObservationIgnored private let controller: MeetingController
    @ObservationIgnored private let settings: MeetingMediaImportSettings
    @ObservationIgnored private let handoff: MeetingMediaHandoff?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var job: Task<StoredMeeting, any Error>?
    @ObservationIgnored private var stopping = false

    init(
        controller: MeetingController,
        settings: MeetingMediaImportSettings = MeetingMediaImportSettings(),
        handoff: MeetingMediaHandoff? = .shared
    ) {
        self.controller = controller
        self.settings = settings
        self.handoff = handoff
        isEnabled = settings.isEnabled
    }

    // MARK: Arrivals

    /// Files picked in Files: shown for review first.
    func picked(_ urls: [URL]) {
        let entries = urls.compactMap { url -> MeetingMediaQueue.Entry? in
            MeetingMediaKind.of(url).map {
                MeetingMediaQueue.Entry(url: url, name: MeetingMediaHandoff.displayName(url), kind: $0, origin: .picked)
            }
        }
        let refused = urls.count - entries.count
        if refused > 0 { problems.append(String(localized: "\(refused) files aren't audio or video and were left out.")) }
        guard !entries.isEmpty else { return }
        present(Review(entries: entries))
    }

    /// An audio or video file opened in Hushrelay from another app: iOS's copy, reviewed first.
    func opened(_ url: URL) {
        // Only iOS's own copy in Hushrelay's Inbox is ever moved or deleted, never a file in place.
        let isCopy = HushrelayInbox.isInInbox(url)
        guard isEnabled, controller.isEnabled, let kind = MeetingMediaKind.of(url) else {
            if isCopy { try? FileManager.default.removeItem(at: url) }
            present(nil)
            return
        }
        let entry = MeetingMediaQueue.Entry(url: url, name: MeetingMediaHandoff.displayName(url), kind: kind, origin: .picked)
        present(Review(entries: [entry], openedCopies: isCopy ? [url] : []))
    }

    /// The review sheet's Transcribe.
    func confirm(_ review: Review) {
        var entries: [MeetingMediaQueue.Entry] = []
        for entry in review.entries {
            guard review.openedCopies.contains(entry.url) else {
                entries.append(entry)
                continue
            }
            // iOS's copy moves into the hand-off, so it waits across a restart like a shared file.
            if let handoff, let item = try? handoff.stage(entry.url, kind: entry.kind, source: .openIn, move: true) {
                entries.append(MeetingMediaQueue.Entry(
                    url: handoff.folder.appendingPathComponent(item.id).appendingPathComponent(item.fileName),
                    name: entry.name, kind: entry.kind, origin: .staged(item.id)
                ))
            } else {
                try? FileManager.default.removeItem(at: entry.url)
                problems.append("\(entry.name): \(MeetingMediaProblem.unreadable.message)")
            }
        }
        add(entries)
    }

    /// The review sheet's Cancel.
    func cancel(_ review: Review) {
        for copy in review.openedCopies { try? FileManager.default.removeItem(at: copy) }
    }

    /// Hushrelay came to the front: files the share extension or a shortcut handed over join the queue,
    /// and files left waiting when the last run ended (out of background time, or the speech model
    /// wasn't ready) start again.
    func appBecameActive() {
        handoff?.sweepAbandoned()
        guard isEnabled, controller.isEnabled else { return }
        let waiting = handoff?.pending().map {
            MeetingMediaQueue.Entry(url: $0.media, name: $0.item.name, kind: $0.item.kind, origin: .staged($0.item.id))
        } ?? []
        add(waiting)
        run()
    }

    /// Stop: the file being transcribed is dropped, and so is everything waiting, handed-over files included.
    func stopAll() {
        stopping = true
        job?.cancel()
        for entry in queue.entries { forget(entry) }
        queue.removeAll()
        if let handoff { for waiting in handoff.pending() { handoff.remove(waiting.item.id) } }
    }

    func clearProblems() {
        problems = []
    }

    private func add(_ entries: [MeetingMediaQueue.Entry]) {
        guard !entries.isEmpty else { return }
        let left = queue.add(entries)
        if left > 0 {
            problems.append(String(localized: "\(left) files were left out: at most \(MeetingMediaQueue.limit) can wait at once."))
        }
        run()
    }

    // MARK: Running

    private func run() {
        guard runTask == nil, !queue.isEmpty, UIApplication.shared.applicationState == .active else { return }
        stopping = false
        runTask = Task { [weak self] in
            await self?.runQueue()
            self?.runTask = nil
            self?.current = nil
        }
    }

    private func runQueue() async {
        do {
            try await controller.transcriber.prepare { _ in }
        } catch {
            // The files stay queued and are tried again when Hushrelay is next in front; say why once.
            let message = UserFacingError.message(for: error, context: .model)
            if problems.last != message { problems.append(message) }
            return
        }
        await MeetingSummaryRun.run(.mediaImport) { [weak self] overall in
            guard let self else { return }
            let total = queue.count
            var done = 0
            while let entry = queue.next, !stopping, !Task.isCancelled {
                current = entry
                progress = 0
                let scoped = transcription(entry, total: max(total, done + queue.count), done: done, overall: overall)
                let job = Task { @MainActor () throws -> StoredMeeting in try await scoped.run() }
                self.job = job
                let result = await withTaskCancellationHandler { await job.result } onCancel: { job.cancel() }
                self.job = nil
                switch result {
                case .success(let stored):
                    try? controller.store.save(stored)
                    MeetingLastTranscript.mark(stored.id)
                    controller.load()
                    finish(entry)
                case .failure(let error as MeetingMediaProblem):
                    problems.append("\(entry.name): \(error.message)")
                    finish(entry)
                case .failure where stopping:
                    break
                case .failure where Task.isCancelled:
                    // Out of background time: the file waits for the next time Hushrelay is open.
                    return
                case .failure:
                    problems.append("\(entry.name): \(MeetingMediaProblem.unreadable.message)")
                    finish(entry)
                }
                done += 1
            }
        }
        // The transcripts' summaries are written now, as after Stop.
        await controller.summarizeQueued()
        // A file handed over while this ran waits for the next run. Stop empties the queue, so
        // anything in it now arrived after Stop.
        if !queue.isEmpty { Task { [weak self] in self?.run() } }
    }

    private func transcription(
        _ entry: MeetingMediaQueue.Entry, total: Int, done: Int, overall: @escaping @Sendable (Double) -> Void
    ) -> ScopedTranscription {
        let transcription = MeetingMediaTranscription(
            url: entry.url,
            name: entry.name,
            kind: entry.kind,
            transcriber: controller.transcriber,
            canUseModel: { [weak controller] in controller?.speechModelIsFree ?? false },
            progress: { [weak self] fraction in
                self?.progress = fraction
                overall((Double(done) + fraction) / Double(max(total, 1)))
            }
        )
        return ScopedTranscription(transcription: transcription, scoped: entry.origin == .picked)
    }

    /// A transcribed or refused file leaves the queue, and a handed-over one is deleted.
    private func finish(_ entry: MeetingMediaQueue.Entry) {
        queue.remove(entry.id)
        forget(entry)
    }

    private func forget(_ entry: MeetingMediaQueue.Entry) {
        if case .staged(let id) = entry.origin { handoff?.remove(id) }
    }

    // MARK: Shortcuts

    /// The outcome of transcribing a file for a shortcut, which has only a short time to answer.
    enum Direct {
        case transcribed(StoredMeeting)
        /// Handed to the queue, for the reason given; Hushrelay transcribes it when it is next open.
        case queued(MeetingMediaIntentPlan.Reason)
        case failed(MeetingMediaProblem)
    }

    /// Transcribes `url` now when it is short and the speech model is free, within `deadline`;
    /// otherwise, or when the time runs out, stages a copy for the queue.
    func transcribeForShortcut(_ url: URL, kind: MeetingMediaKind, deadline: Duration = .seconds(25)) async -> Direct {
        let durationMs = await Self.durationMs(url)
        let plan = MeetingMediaIntentPlan.decide(durationMs: durationMs, modelFree: controller.speechModelIsFree, importing: isRunning)
        if case .queue(let reason) = plan { return stage(url, kind: kind, reason: reason) }
        let transcription = MeetingMediaTranscription(
            url: url,
            name: MeetingMediaHandoff.displayName(url),
            kind: kind,
            transcriber: controller.transcriber,
            canUseModel: { [weak controller] in controller?.speechModelIsFree ?? false },
            progress: { _ in }
        )
        let transcriber = controller.transcriber
        let job = Task { @MainActor () throws -> StoredMeeting in
            try await transcriber.prepare { _ in }
            return try await transcription.run()
        }
        switch await MeetingMediaDeadline.race(job, deadline: deadline) {
        case .finished(.success(let stored)):
            try? controller.store.save(stored)
            MeetingLastTranscript.mark(stored.id)
            controller.load()
            return .transcribed(stored)
        case .finished(.failure(let problem as MeetingMediaProblem)):
            return .failed(problem)
        case .finished(.failure):
            return .failed(.unreadable)
        case .timedOut:
            return stage(url, kind: kind, reason: .slow)
        }
    }

    private func stage(_ url: URL, kind: MeetingMediaKind, reason: MeetingMediaIntentPlan.Reason) -> Direct {
        guard let handoff, (try? handoff.stage(url, kind: kind, source: .shortcut, move: false)) != nil else {
            return .failed(.unreadable)
        }
        return .queued(reason)
    }

    static func durationMs(_ url: URL) async -> Int? {
        guard let duration = try? await AVURLAsset(url: url).load(.duration), duration.isNumeric else { return nil }
        return Int(duration.seconds * 1000)
    }

    // MARK: Review sheet

    private func present(_ review: Review?) {
        let sheet = MeetingMediaReviewSheet(importer: self, review: review)
        HushrelayInbox.presentOnTop(sheet)
    }
}

/// Holds a picked file's security scope while it is read.
@MainActor
private struct ScopedTranscription {
    let transcription: MeetingMediaTranscription
    let scoped: Bool

    func run() async throws -> StoredMeeting {
        let accessed = scoped && transcription.url.startAccessingSecurityScopedResource()
        defer { if accessed { transcription.url.stopAccessingSecurityScopedResource() } }
        return try await transcription.run()
    }
}

/// Whether a shortcut transcribes a file at once or leaves it for Hushrelay to transcribe when open.
nonisolated enum MeetingMediaIntentPlan: Equatable, Sendable {
    nonisolated enum Reason: Equatable, Sendable {
        /// Longer than a shortcut can wait for.
        case long(minutes: Int)
        /// Dictation, a meeting or another file has the speech model.
        case busy
        /// It started, but the shortcut's time ran out first.
        case slow

        var message: String {
            switch self {
            case .long(let minutes):
                String(localized: "This file is about \(minutes) minutes long, longer than a shortcut can wait. Hushrelay transcribes it the next time it's open; then Get last transcript returns it.")
            case .busy:
                String(localized: "Hushrelay is busy with dictation, a meeting or another file. It transcribes this one the next time it's open; then Get last transcript returns it.")
            case .slow:
                String(localized: "Transcribing took longer than a shortcut can wait. Hushrelay finishes it the next time it's open; then Get last transcript returns it.")
            }
        }
    }

    case now
    case queue(Reason)

    /// Up to five minutes of sound is transcribed while the shortcut waits.
    static let directLimitMs = 5 * 60_000

    static func decide(durationMs: Int?, modelFree: Bool, importing: Bool) -> MeetingMediaIntentPlan {
        if let durationMs, durationMs > directLimitMs {
            return .queue(.long(minutes: Int((Double(durationMs) / 60_000).rounded())))
        }
        guard modelFree, !importing else { return .queue(.busy) }
        return .now
    }
}

/// Answers by `deadline` whether or not `job` is done; a job still running then is cancelled.
@MainActor
enum MeetingMediaDeadline {
    enum Outcome<Value: Sendable>: Sendable {
        case finished(Result<Value, any Error>)
        case timedOut
    }

    static func race<Value: Sendable>(_ job: Task<Value, any Error>, deadline: Duration) async -> Outcome<Value> {
        let once = OnceOutcome<Value>()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            Task { @MainActor in once.resume(.finished(await job.result)) }
            Task { @MainActor in
                try? await Task.sleep(for: deadline)
                job.cancel()
                once.resume(.timedOut)
            }
        }
    }
}

@MainActor
private final class OnceOutcome<Value: Sendable> {
    var continuation: CheckedContinuation<MeetingMediaDeadline.Outcome<Value>, Never>?

    func resume(_ outcome: MeetingMediaDeadline.Outcome<Value>) {
        continuation?.resume(returning: outcome)
        continuation = nil
    }
}

extension MeetingMediaHandoff {
    /// Deletes hand-offs that never finished arriving: the share extension or Hushrelay ended while a
    /// file was being moved in, so its folder holds audio that no manifest names and nothing else
    /// would delete. A folder younger than `age` may still be arriving and stays.
    func sweepAbandoned(now: Date = Date(), olderThan age: TimeInterval = 3600) {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.creationDateKey]
        )) ?? []
        guard !folders.isEmpty else { return }
        let waiting = Set(pending().map(\.item.id))
        for itemFolder in folders where !waiting.contains(itemFolder.lastPathComponent) {
            let created = (try? itemFolder.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            if let created, now.timeIntervalSince(created) < age { continue }
            try? FileManager.default.removeItem(at: itemFolder)
        }
    }
}

/// The meeting whose transcript was finished last on this iPhone, for Get last transcript.
nonisolated enum MeetingLastTranscript {
    static let key = "meetings.lastTranscriptID"

    static func mark(_ id: String, defaults: UserDefaults = .standard) {
        defaults.set(id, forKey: key)
    }

    /// The marked meeting when it still exists, else the newest one with a transcript.
    static func find(in meetings: [StoredMeeting], defaults: UserDefaults = .standard) -> StoredMeeting? {
        let finished = meetings.filter { $0.status != .recording && $0.status != .processing && !$0.meeting.segments.isEmpty }
        if let id = defaults.string(forKey: key), let marked = finished.first(where: { $0.id == id }) { return marked }
        return finished.max { $0.meeting.start.utcMs < $1.meeting.start.utcMs }
    }
}

/// A meeting's lines as plain text: each line's cleaned words (or what was heard), optionally
/// after its time from the start, `[m:ss]` or `[h:mm:ss]`.
nonisolated enum MeetingTranscriptText {
    static func render(_ stored: StoredMeeting, timestamps: Bool) -> String {
        stored.meeting.segments.compactMap { segment -> String? in
            let text = segment.cleaned.isEmpty ? segment.text : segment.cleaned
            guard !text.isEmpty else { return nil }
            return timestamps ? "[\(stamp(segment.startMs))] \(text)" : text
        }
        .joined(separator: "\n")
    }

    static func stamp(_ ms: Int) -> String {
        let seconds = max(0, ms) / 1000
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// A file name from the meeting's title: no path characters, at most 80 characters.
    static func fileName(_ stored: StoredMeeting) -> String {
        let unsafe = CharacterSet(charactersIn: "/\\:?*\"<>|").union(.controlCharacters).union(.newlines)
        let base = String(String.UnicodeScalarView(stored.displayTitle.unicodeScalars.filter { !unsafe.contains($0) }))
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return String((base.isEmpty ? "Transcript" : base).prefix(80)) + ".txt"
    }
}
