import Foundation

/// Turns what the microphone heard into the meeting's lines, and a finished meeting into its
/// summary. No recording, no UI, and nothing but this iPhone.
nonisolated enum MeetingPipeline {
    /// The line for one chunk: the recognizer's words as `text`, the same line after `TranscriptFormatter`'s
    /// rules as `cleaned`. nil when nothing was said that a file could carry.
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

    /// The meeting as the person's iPhone leaves it once recording is over: duration set, cleanup
    /// `rules`, and a summary with decisions, next steps and chapters when this iPhone can write
    /// one. With no `generator` the transcript stands alone and the summarizer is `none`.
    ///
    /// With speakers told apart, lines are read with who said them and next-step owners are checked
    /// against the line they cite. `liveChapters` (Labs › Live meeting notes), two or more, replace the
    /// stretch-by-stretch chapters, whose boundaries fall wherever a stretch fills.
    static func finish(
        _ stored: StoredMeeting,
        durationMs: Int? = nil,
        generator: (any MeetingNotesGenerating)?,
        unavailableReason: String?,
        liveChapters: [HushrelayMeetingChapter] = [],
        now: Date = Date()
    ) async -> StoredMeeting {
        var stored = stored
        if let durationMs {
            let lastEnd = stored.meeting.segments.map(\.endMs).max() ?? 0
            stored.meeting.durationMs = min(max(durationMs, lastEnd), HushrelayMeetingReader.Limit.timeMs)
        }
        stored.meeting.cleanup = .rules
        stored.meeting.summary = nil
        stored.meeting.chapters = []
        stored.meeting.summarizer = HushrelayMeetingSummarizer(engine: .none)
        stored.summaryNote = nil

        let voices = MeetingVoices.shown(stored)
        let lines = stored.meeting.segments.map { segment in
            MeetingLine(
                startMs: segment.startMs,
                text: segment.cleaned.isEmpty ? segment.text : segment.cleaned,
                speaker: voices.isEmpty ? nil : segment.speaker
            )
        }
        if liveChapters.count >= 2 { stored.meeting.chapters = liveChapters }
        if let generator {
            let legend = voices.isEmpty ? nil : MeetingSpeakerLegend(voices: voices)
            if let result = await MeetingSummarizer(generator: generator, legend: legend).summarize(lines, now: now) {
                stored.meeting.summary = result.summary
                if liveChapters.count < 2 { stored.meeting.chapters = result.chapters }
                stored.meeting.summarizer = HushrelayMeetingSummarizer(engine: .appleFoundationModels)
            } else if !lines.isEmpty {
                stored.summaryNote = String(localized: "There was too little speech to summarize, or Apple Intelligence gave no summary.")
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
    /// The words in a chunk; nil when nobody spoke.
    func transcribe(_ audio: URL) async throws -> String?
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

    func transcribe(_ audio: URL) async throws -> String? {
        guard let engine else { return nil }
        do {
            let text = try await engine.transcribe(audio)
            return text.isEmpty ? nil : text
        } catch let error as NoSpeechError where error.meansNoSpeech {
            return nil
        }
    }
}
