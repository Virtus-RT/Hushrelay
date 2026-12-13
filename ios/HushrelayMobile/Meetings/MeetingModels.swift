import Foundation

/// A meeting on this iPhone: the portable meeting (`HushrelayMeeting`, one source of truth for the
/// file) and where it is in its life. Audio is never part of it.
nonisolated struct StoredMeeting: Codable, Equatable, Identifiable, Sendable {
    nonisolated enum Status: String, Codable, Sendable {
        case recording
        case processing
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

    init(meeting: HushrelayMeeting, status: Status, summaryNote: String? = nil, voices: [MeetingVoice] = []) {
        self.meeting = meeting
        self.status = status
        self.summaryNote = summaryNote
        self.voices = voices
    }

    private enum CodingKeys: String, CodingKey {
        case meeting, status, summaryNote, voices
    }

    /// A meeting saved before voices existed reads with none.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        meeting = try container.decode(HushrelayMeeting.self, forKey: .meeting)
        status = try container.decode(Status.self, forKey: .status)
        summaryNote = try container.decodeIfPresent(String.self, forKey: .summaryNote)
        voices = try container.decodeIfPresent([MeetingVoice].self, forKey: .voices) ?? []
    }

    var id: String { meeting.id }

    var startDate: Date { Date(timeIntervalSince1970: Double(meeting.start.utcMs) / 1000) }

    /// The meeting's title, or its start in the zone it was recorded in.
    var displayTitle: String { meeting.title ?? MeetingTitle.make(start: meeting.start) }
}

/// Settings › Labs › Meetings: new and unproven, so off until turned on.
nonisolated struct MeetingLabs: Sendable {
    /// Tell speakers apart by voice, on this iPhone, with voice prints kept only in RAM.
    static let speakersKey = "meetings.labs.speakers"
    /// Live chapters, decisions and next steps from Apple's on-device model while the app is open.
    static let liveNotesKey = "meetings.labs.liveNotes"
    private let suite: String?

    init(suite: String? = nil) {
        self.suite = suite
    }

    private var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    var speakers: Bool {
        get { defaults.bool(forKey: Self.speakersKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.speakersKey) }
    }

    var liveNotes: Bool {
        get { defaults.bool(forKey: Self.liveNotesKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.liveNotesKey) }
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

/// Where a recording is cut into chunks for transcription: no sooner than `minSeconds`, at the
/// first quiet moment after that, and never later than `maxSeconds`, so a word is rarely cut.
nonisolated struct MeetingChunker: Sendable {
    static let sampleRate = 16_000.0

    /// With speakers told apart, lines are cut short so most hold one voice: a line is labelled whole.
    static let speakers = MeetingChunker(minSeconds: 4, maxSeconds: 15)

    var minSeconds = 20.0
    var maxSeconds = 40.0
    /// Root-mean-square level (0 to 1) under which a stretch of audio counts as quiet.
    var quietLevel: Float = 0.012
    private(set) var frames = 0

    var seconds: Double { Double(frames) / Self.sampleRate }

    /// Adds `frames` heard at `level` and says whether the chunk ends here.
    mutating func add(frames added: Int, level: Float) -> Bool {
        frames += added
        guard seconds >= minSeconds else { return false }
        return seconds >= maxSeconds || level < quietLevel
    }

    mutating func reset() {
        frames = 0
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
