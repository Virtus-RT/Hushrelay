import Foundation

/// A meeting on this iPhone: the portable meeting (`HushrelayMeeting`, one source of truth for the
/// file), where it is in its life, and what only this iPhone keeps (bookmarked moments, invitees'
/// first names). Audio is never part of it.
nonisolated struct StoredMeeting: Codable, Equatable, Identifiable, Sendable {
    nonisolated enum Status: String, Codable, Sendable {
        case recording
        /// Recording is over; the last turns are being heard.
        case processing
        /// The transcript is complete and the summary is still to write: it is written while
        /// Hushrelay is open, so stopping from the Lock Screen never loses it.
        case queued
        case complete
        /// Hushrelay ended, or the speech model failed, before Stop: the lines already heard are kept.
        case interrupted
    }

    var meeting: HushrelayMeeting
    var status: Status
    /// Why there is no summary, in words, when this iPhone could not write one.
    var summaryNote: String?
    /// The voices told apart (Labs › Speakers in meetings): labels and names only, never a voice print.
    var voices: [MeetingVoice] = []
    /// First names of the calendar event's invitees: hints for the transcript and the summary.
    /// Other people's data, so never exported.
    var people: [String] = []
    /// Added from a `.hushrelaymeeting` file rather than recorded here.
    var imported = false
    /// Transcribed here from an audio or video file (Labs › Import audio and video), not recorded.
    var fromMedia = false
    /// The language the transcript was heard in (BCP 47), so a summary written later names it.
    var language: String?
    /// The template the summary was written with (Labs › Summary templates). The file format has no
    /// place for it, so it stays on this iPhone.
    var summaryTemplate: MeetingTemplate?

    var id: String { meeting.id }

    /// Moments the person bookmarked, with their labels: the meeting's own (version 2 of the file).
    var moments: [MeetingMoment] {
        get { meeting.moments }
        set { meeting.moments = newValue }
    }

    var startDate: Date { Date(timeIntervalSince1970: Double(meeting.start.utcMs) / 1000) }

    /// The meeting's title, or its start in the zone it was recorded in.
    var displayTitle: String { meeting.title ?? MeetingTitle.make(start: meeting.start) }

    init(meeting: HushrelayMeeting, status: Status, summaryNote: String? = nil, voices: [MeetingVoice] = []) {
        self.meeting = meeting
        self.status = status
        self.summaryNote = summaryNote
        self.voices = voices
    }

    /// Meetings saved before voices, moments, people and imports existed read with none.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        meeting = try container.decode(HushrelayMeeting.self, forKey: .meeting)
        status = try container.decode(Status.self, forKey: .status)
        summaryNote = try container.decodeIfPresent(String.self, forKey: .summaryNote)
        voices = try container.decodeIfPresent([MeetingVoice].self, forKey: .voices) ?? []
        if meeting.moments.isEmpty {
            // Before version 2 a meeting kept its bookmarks beside the portable meeting.
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            meeting.moments = try legacy.decodeIfPresent([MeetingMoment].self, forKey: .moments) ?? []
        }
        people = try container.decodeIfPresent([String].self, forKey: .people) ?? []
        imported = try container.decodeIfPresent(Bool.self, forKey: .imported) ?? false
        fromMedia = try container.decodeIfPresent(Bool.self, forKey: .fromMedia) ?? false
        language = try container.decodeIfPresent(String.self, forKey: .language)
        // A template this version can't read (a newer preset) never costs the meeting.
        summaryTemplate = (try? container.decodeIfPresent(MeetingTemplate.self, forKey: .summaryTemplate)) ?? nil
    }
}

private enum LegacyKeys: String, CodingKey {
    case moments
}

/// A moment the person bookmarked from the Lock Screen, the Dynamic Island, a shortcut or the app, with the
/// label they gave it.
typealias MeetingMoment = HushrelayMeetingMoment

nonisolated enum MeetingMoments {
    /// A bookmark is never more than this many in one meeting.
    static let limit = 200

    /// The line a moment points at: the last one that had begun by then, since a bookmark follows
    /// what was just said. nil before anyone spoke.
    static func lineIndex(at atMs: Int, in segments: [HushrelayMeetingSegment]) -> Int? {
        segments.lastIndex { $0.startMs <= atMs }
    }

    /// A bookmark's label as a reader keeps it: one line, cut at 120 characters; nil when nothing usable is left.
    static func label(_ typed: String) -> String? {
        let limit = HushrelayMeetingReader.Limit.momentText
        let cut = String(String.UnicodeScalarView(HushrelayWordsText.cleanLine(typed).unicodeScalars.prefix(limit)))
        let label = HushrelayWordsText.cleanLine(cut)
        return HushrelayMeetingReader.lineProblem(label, limit: limit) == nil ? label : nil
    }
}

/// Settings › Labs › Meetings: new and unproven, so off until turned on.
nonisolated struct MeetingLabs: Sendable {
    /// Tell speakers apart by voice, on this iPhone, with voice prints kept only in RAM.
    static let speakersKey = "meetings.labs.speakers"
    /// Live chapters, decisions and next steps from Apple's on-device model while the app is open.
    static let liveNotesKey = "meetings.labs.liveNotes"
    /// Write a summary again with a preset or a saved prompt.
    static let templatesKey = "meetings.labs.templates"
    /// Ask Apple's on-device model about one meeting; answers cite its lines and are never saved.
    static let chatKey = "meetings.labs.chat"
    private let suite: String?

    init(suite: String? = nil) {
        self.suite = suite
    }

    var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    var speakers: Bool {
        get { defaults.bool(forKey: Self.speakersKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.speakersKey) }
    }

    var liveNotes: Bool {
        get { defaults.bool(forKey: Self.liveNotesKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.liveNotesKey) }
    }

    /// Export as Markdown, text, SRT or WebVTT, one meeting or several.
    static let exportFormatsKey = "meetings.labs.exportFormats"
    /// Search meetings in Hushrelay, never in the system's index.
    static let searchKey = "meetings.labs.search"
    /// Tags on meetings, a tag filter, and labels on bookmarks.
    static let tagsKey = "meetings.labs.tags"
    /// Save each finished meeting as Markdown in a folder the person chose.
    static let autoExportKey = "meetings.labs.autoExport"

    var exportFormats: Bool {
        get { defaults.bool(forKey: Self.exportFormatsKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.exportFormatsKey) }
    }

    var search: Bool {
        get { defaults.bool(forKey: Self.searchKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.searchKey) }
    }

    var tags: Bool {
        get { defaults.bool(forKey: Self.tagsKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.tagsKey) }
    }

    var autoExport: Bool {
        get { defaults.bool(forKey: Self.autoExportKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.autoExportKey) }
    }

    var templates: Bool {
        get { defaults.bool(forKey: Self.templatesKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.templatesKey) }
    }

    var chat: Bool {
        get { defaults.bool(forKey: Self.chatKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.chatKey) }
    }
}

/// Settings › Meetings. Meetings are on by default on iPhone: recording starts only when the
/// person presses Record.
nonisolated struct MeetingsSettings: Sendable {
    static let key = "meetings.enabled"
    private let suite: String?

    init(suite: String? = nil) {
        self.suite = suite
    }

    private var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    var isEnabled: Bool {
        get { defaults.object(forKey: Self.key) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.key) }
    }
}

nonisolated enum MeetingTitle {
    /// "Meeting, 12 Dec 2026, 14:21": the start in the zone it was recorded in, never a name the
    /// person didn't give.
    static func make(start: HushrelayMeetingStart, locale: Locale = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(start.utcMs) / 1000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: start.offsetSeconds) ?? .gmt
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return String(localized: "Meeting, \(formatter.string(from: date))")
    }
}

/// The text of a meeting line: what the recognizer heard, and the same line after the rules.
nonisolated enum MeetingText {
    /// Raw text a file may carry: no control or hidden characters, ends trimmed. Nothing else changes.
    static func sanitize(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in HushrelayWordsText.cleanWrite(text).unicodeScalars where !HushrelayWordsText.isHidden(scalar, inWrite: true) {
            scalars.append(scalar)
        }
        return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The cleaned line: `TranscriptFormatter`'s polished rules (fillers and false starts out, spacing
    /// and capitals fixed), which never translate or summarize. Empty when the line was only fillers.
    static func cleaned(_ raw: String, language: String?) -> String {
        sanitize(TranscriptFormatter.format(raw, style: .polished, language: language))
    }
}

/// Where a recording is cut into turns: a turn starts when someone speaks and ends at the first
/// pause of `pauseSeconds`, or at the first quiet moment after `maxSeconds` (never later than
/// `hardMaxSeconds`), so a word is rarely cut and silence between turns is never kept. Speech is
/// sound above the room's own level, which the detector follows as it changes.
nonisolated struct MeetingTurnDetector: Sendable {
    static let sampleRate = 16_000.0

    /// With speakers told apart, turns are cut short so most hold one voice: a turn's lines are labelled whole.
    static let speakers = MeetingTurnDetector(maxSeconds: 12, hardMaxSeconds: 15)

    enum Step: Equatable {
        /// Silence outside a turn: not written.
        case outside
        /// Speech begins a turn here.
        case start
        case inside
        /// The turn ends; its last `trailingSilence` frames were the pause that ended it.
        case end(trailingSilence: Int)
    }

    var pauseSeconds = 0.8
    var maxSeconds = 30.0
    var hardMaxSeconds = 40.0
    /// Root-mean-square level (0 to 1) under which sound is never speech: low, since a turn of
    /// noise costs only a transcription that finds no words, and a dropped voice is lost.
    var quietLevel: Float = 0.004
    /// How far above the room's level sound must be to count as speech.
    var speechRatio: Float = 2
    /// How slowly the room's level rises to a sound that doesn't stop, in seconds.
    var riseSeconds = 30.0
    private(set) var noiseFloor: Float = 0.004
    private(set) var inTurn = false
    private(set) var frames = 0
    private(set) var trailingSilence = 0

    var seconds: Double { Double(frames) / Self.sampleRate }

    func isSpeech(_ level: Float) -> Bool {
        level >= max(quietLevel, noiseFloor * speechRatio)
    }

    mutating func add(frames added: Int, level: Float) -> Step {
        let speech = isSpeech(level)
        // The room's level falls at once to anything quieter and rises slowly, so a steady fan or
        // hum stops counting as speech within a minute, while the gaps between a speaker's words
        // keep pulling it back down.
        if level < noiseFloor {
            noiseFloor = max(level, 0.0005)
        } else {
            noiseFloor += (level - noiseFloor) * Float(min(1, Double(added) / (Self.sampleRate * riseSeconds)))
        }
        guard inTurn else {
            guard speech else { return .outside }
            inTurn = true
            frames = added
            trailingSilence = 0
            return .start
        }
        frames += added
        trailingSilence = speech ? 0 : trailingSilence + added
        let pause = Double(trailingSilence) / Self.sampleRate
        if pause >= pauseSeconds || (seconds >= maxSeconds && !speech) || seconds >= hardMaxSeconds {
            let silence = trailingSilence
            reset()
            return .end(trailingSilence: silence)
        }
        return .inside
    }

    /// Ends the turn where it stands (an interruption, a route change, Stop).
    mutating func reset() {
        inTurn = false
        frames = 0
        trailingSilence = 0
    }
}

nonisolated enum MeetingDevice {
    /// The hardware model and system: `iPhone17,1` and `iOS 26.1`, never the name the person gave the iPhone.
    static func current() -> HushrelayMeetingDevice {
        var system = utsname()
        uname(&system)
        let model = withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { String(cString: $0) }
        }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let os = "iOS \(version.majorVersion).\(version.minorVersion)"
            + (version.patchVersion > 0 ? ".\(version.patchVersion)" : "")
        return HushrelayMeetingDevice(kind: .iphone, model: model, os: os)
    }
}
