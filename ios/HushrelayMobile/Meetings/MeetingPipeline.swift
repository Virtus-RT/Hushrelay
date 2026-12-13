import Foundation

/// A word the recognizer placed in time, in milliseconds from the start of the turn's audio.
nonisolated struct MeetingWord: Equatable, Sendable {
    var text: String
    var startMs: Int
    var endMs: Int
}

/// What the recognizer heard in one turn: its text and, from an engine that times its words, the words.
nonisolated struct MeetingHeard: Equatable, Sendable {
    var text: String
    var words: [MeetingWord] = []
}

/// Turns what the microphone heard into the meeting's lines, and a finished meeting into its
/// summary. No recording, no UI, and nothing but this iPhone.
nonisolated enum MeetingPipeline {
    /// A silence between two timed words at least this long starts a new line within a turn.
    static let lineGapMs = 900

    /// The line for one stretch of speech: the recognizer's words as `text`, the same line after
    /// `TranscriptFormatter`'s rules as `cleaned`. nil when nothing was said that a file could carry.
    static func segment(startMs: Int, endMs: Int, heard: String, language: String?) -> HushrelayMeetingSegment? {
        let text = MeetingText.sanitize(heard)
        guard HushrelayWordsText.hasLetterOrDigit(text) else { return nil }
        return HushrelayMeetingSegment(
            startMs: startMs,
            endMs: max(startMs, endMs),
            source: .room,
            text: text,
            cleaned: MeetingText.cleaned(text, language: language)
        )
    }

    /// The lines for one turn. With timed words each line starts at its first word and ends at its
    /// last, and a long silence inside the turn starts a new line; without them the turn is one line.
    static func segments(
        turnStartMs: Int, turnEndMs: Int, heard: MeetingHeard, language: String?
    ) -> [HushrelayMeetingSegment] {
        let words = heard.words.filter { !$0.text.isEmpty }
        let joined = words.map(\.text).joined(separator: " ")
        // Timings are trusted only when they spell the text that was heard.
        guard !words.isEmpty, HushrelayWordsText.key(joined) == HushrelayWordsText.key(heard.text) else {
            return segment(startMs: turnStartMs, endMs: turnEndMs, heard: heard.text, language: language).map { [$0] } ?? []
        }
        var groups: [[MeetingWord]] = [[]]
        for word in words {
            if let last = groups[groups.count - 1].last, word.startMs - last.endMs >= lineGapMs { groups.append([]) }
            groups[groups.count - 1].append(word)
        }
        return groups.compactMap { group in
            guard let first = group.first, let last = group.last else { return nil }
            let start = min(max(turnStartMs, turnStartMs + first.startMs), turnEndMs)
            let end = min(max(start, turnStartMs + last.endMs), turnEndMs)
            return segment(startMs: start, endMs: end, heard: group.map(\.text).joined(separator: " "), language: language)
        }
    }

    /// The meeting once recording is over and every turn is heard: duration set, cleanup `rules`,
    /// and its summary still to write (`queued`), so a quit before the summary loses nothing.
    static func endTranscript(_ stored: StoredMeeting, durationMs: Int?) -> StoredMeeting {
        var stored = stored
        if let durationMs {
            let lastEnd = stored.meeting.segments.map(\.endMs).max() ?? 0
            stored.meeting.durationMs = min(max(durationMs, lastEnd), HushrelayMeetingReader.Limit.timeMs)
        }
        stored.meeting.cleanup = .rules
        stored.status = .queued
        return stored
    }

    /// What the summarizer reads: each line's cleaned words, starred where the person bookmarked it,
    /// with who said it when `speakers`.
    static func lines(of stored: StoredMeeting, speakers: Bool = false) -> [MeetingLine] {
        let segments = stored.meeting.segments
        let marked = Set(stored.moments.compactMap { MeetingMoments.lineIndex(at: $0.atMs, in: segments) })
        return segments.enumerated().map { index, segment in
            MeetingLine(
                startMs: segment.startMs,
                text: segment.cleaned.isEmpty ? segment.text : segment.cleaned,
                speaker: speakers ? segment.speaker : nil,
                bookmarked: marked.contains(index)
            )
        }
    }

    /// The meeting with its summary, decisions, next steps and chapters when this iPhone can write
    /// them; with no `generator` the transcript stands alone and the summarizer is `none`. nil when
    /// the model couldn't answer now: the meeting stays `queued` and is summarized later.
    ///
    /// With speakers told apart, lines are read with who said them and next-step owners are checked
    /// against the line they cite. `liveChapters` (Labs › Live meeting notes), two or more, replace the
    /// stretch-by-stretch chapters, whose boundaries fall wherever a stretch fills.
    static func summarize(
        _ stored: StoredMeeting,
        generator: (any MeetingNotesGenerating)?,
        unavailableReason: String?,
        liveChapters: [HushrelayMeetingChapter] = [],
        now: Date = Date(),
        progress: (@Sendable (Double) -> Void)? = nil
    ) async -> StoredMeeting? {
        var stored = stored
        stored.meeting.summary = nil
        stored.meeting.chapters = []
        stored.meeting.summarizer = HushrelayMeetingSummarizer(engine: .none)
        stored.summaryNote = nil
        let voices = MeetingVoices.shown(stored)
        let lines = lines(of: stored, speakers: !voices.isEmpty)
        if liveChapters.count >= 2 { stored.meeting.chapters = liveChapters }
        if let generator {
            let legend = voices.isEmpty ? nil : MeetingSpeakerLegend(voices: voices)
            switch await MeetingSummarizer(generator: generator, legend: legend, progress: progress).summarize(lines, now: now) {
            case .summarized(let result):
                stored.meeting.summary = result.summary
                if liveChapters.count < 2 { stored.meeting.chapters = result.chapters }
                stored.meeting.summarizer = HushrelayMeetingSummarizer(engine: .appleFoundationModels)
            case .nothing:
                if !lines.isEmpty {
                    stored.summaryNote = String(localized: "There was too little speech to summarize, or Apple Intelligence gave no summary.")
                }
            case .deferred:
                return nil
            }
        } else {
            stored.summaryNote = unavailableReason
        }
        stored.status = .complete
        return stored
    }
}

/// Where the speech comes from: Hushrelay's own dictation engine, on this iPhone.
@MainActor
protocol MeetingTranscribing: AnyObject {
    /// The language the transcript is in (BCP 47), once prepared.
    var languageIdentifier: String { get }
    func prepare(progress: @escaping @Sendable (String) -> Void) async throws
    /// The words in a turn, timed where the engine times them; nil when nobody spoke.
    /// `vocabulary` holds names to listen for (the invitees'), where the engine takes hints.
    func transcribe(_ audio: URL, vocabulary: [String]) async throws -> MeetingHeard?
}

/// `SpeechTranscriber` on iOS 26, Parakeet before it (or whichever engine Settings picked): the
/// engine dictation already uses, so a meeting never loads a second copy of a model.
@MainActor
final class LocalMeetingTranscriber: MeetingTranscribing {
    private let dictation: DictationController
    private var engine: (any LocalTranscribing)?
    private(set) var languageIdentifier = "en-US"

    init(dictation: DictationController) {
        self.dictation = dictation
    }

    func prepare(progress: @escaping @Sendable (String) -> Void) async throws {
        if engine == nil {
            if dictation.isModelReady {
                engine = dictation.transcriber
            } else {
                let fresh = await DictationController.defaultTranscriber()
                try await fresh.prepare { progress($0.detail) }
                engine = fresh
            }
        }
        if let engine { languageIdentifier = await engine.languageIdentifier }
    }

    func transcribe(_ audio: URL, vocabulary: [String]) async throws -> MeetingHeard? {
        guard let engine else { return nil }
        do {
            let heard = try await engine.transcribeTimed(audio, vocabulary: vocabulary)
            return heard.text.isEmpty ? nil : heard
        } catch let error as NoSpeechError where error.meansNoSpeech {
            return nil
        }
    }
}
