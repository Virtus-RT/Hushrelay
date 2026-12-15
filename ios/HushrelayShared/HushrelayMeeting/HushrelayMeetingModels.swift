import Foundation

/// Why a meeting file was refused; nothing of it is kept or shown entry by entry
/// (`docs/specs/hushrelay-meeting.md`, "Reasons").
nonisolated enum HushrelayMeetingRefusal: String, Sendable, CaseIterable {
    case tooLarge, notUTF8, empty, tooDeep, duplicateKey, notJSON, notAnObject, notHushrelayMeeting, badVersion,
         badMeeting
}

/// Why one part of a file that was read was left out.
nonisolated enum HushrelayMeetingSkipReason: String, Sendable, CaseIterable {
    case badPart, badEntry, badField, unknownField, hiddenCharacters, noLetters, tooLong, badTiming, duplicate,
         overLimit
}

/// A place in a file (`segments[3].speaker`) and why it was skipped.
nonisolated struct HushrelayMeetingSkip: Hashable, Sendable {
    var path: String
    var reason: HushrelayMeetingSkipReason
}

/// The instant Record was pressed: Unix milliseconds, and the offset from UTC in force then.
nonisolated struct HushrelayMeetingStart: Equatable, Sendable, Codable {
    var utcMs: Int
    var offsetSeconds: Int
    var timeZone: String?
}

nonisolated struct HushrelayMeetingMadeBy: Equatable, Sendable, Codable {
    var app: String?
    var version: String?
}

nonisolated struct HushrelayMeetingDevice: Equatable, Sendable, Codable {
    nonisolated enum Kind: String, Sendable, CaseIterable, Codable {
        case mac, windows, linux, iphone, ipad, android
    }

    var kind: Kind?
    var model: String?
    var os: String?
}

nonisolated enum HushrelayMeetingCleanup: String, Sendable, Codable {
    case rules, none, unknown
}

nonisolated struct HushrelayMeetingSpeaker: Equatable, Sendable, Codable {
    var id: String
    var name: String
}

nonisolated enum HushrelayMeetingSource: String, Sendable, Codable, CaseIterable {
    case microphone, system, room
}

nonisolated struct HushrelayMeetingSegment: Equatable, Sendable, Codable {
    var startMs: Int
    var endMs: Int
    var source: HushrelayMeetingSource
    /// What the recognizer heard.
    var text: String
    /// The same line after cleaning; empty when it was only fillers.
    var cleaned: String
    var speaker: String?
}

nonisolated enum HushrelayMeetingEngine: String, Sendable, Codable, CaseIterable {
    case appleFoundationModels, geminiNano, opencode, none, unknown
}

nonisolated struct HushrelayMeetingSummarizer: Equatable, Sendable, Codable {
    var engine: HushrelayMeetingEngine
    var model: String?
}

nonisolated struct HushrelayMeetingNextStep: Equatable, Sendable, Codable {
    var text: String
    var owner: String?
}

nonisolated struct HushrelayMeetingSummary: Equatable, Sendable, Codable {
    var text = ""
    var decisions: [String] = []
    var nextSteps: [HushrelayMeetingNextStep] = []
    var generatedAtMs: Int?
    var excerpted: Bool?
}

nonisolated struct HushrelayMeetingChapter: Equatable, Sendable, Codable {
    var title: String
    var summary = ""
    var startMs: Int
}

/// A timed mark (version 2): a bookmark the person pressed, with its optional label, or the moment a
/// decision was made.
nonisolated struct HushrelayMeetingMoment: Equatable, Sendable, Codable {
    nonisolated enum Kind: String, Sendable, Codable {
        case bookmark, decision
    }

    /// Milliseconds from the moment Record was pressed.
    var atMs: Int
    var kind = Kind.bookmark
    /// A bookmark's label, or a decision's text.
    var text: String?

    init(atMs: Int, kind: Kind = .bookmark, text: String? = nil) {
        self.atMs = atMs
        self.kind = kind
        self.text = text
    }

    /// Bookmarks saved before labels existed hold only `atMs`.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        atMs = try container.decode(Int.self, forKey: .atMs)
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .bookmark
        text = try container.decodeIfPresent(String.self, forKey: .text)
    }
}

/// One meeting as the file carries it: what a reader returns and a writer takes.
nonisolated struct HushrelayMeeting: Equatable, Sendable, Codable {
    var id: String
    var title: String?
    var start: HushrelayMeetingStart
    var durationMs: Int
    var device = HushrelayMeetingDevice()
    var callApp: String?
    var cleanup = HushrelayMeetingCleanup.unknown
    var speakers: [HushrelayMeetingSpeaker] = []
    var segments: [HushrelayMeetingSegment] = []
    var summarizer = HushrelayMeetingSummarizer(engine: .none)
    var summary: HushrelayMeetingSummary?
    var chapters: [HushrelayMeetingChapter] = []
    var chaptersRefined = false
    /// Version 2: the person's own labels, kept by `HushrelayMeetingTags`' rules.
    var tags: [String] = []
    /// Version 2: bookmarks, in time order.
    var moments: [HushrelayMeetingMoment] = []
    /// Version 2: the name of the summary template the summary followed.
    var templateName: String?
}

nonisolated extension HushrelayMeeting {
    /// Meetings saved before version 2 hold none of its fields.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        start = try container.decode(HushrelayMeetingStart.self, forKey: .start)
        durationMs = try container.decode(Int.self, forKey: .durationMs)
        device = try container.decodeIfPresent(HushrelayMeetingDevice.self, forKey: .device) ?? HushrelayMeetingDevice()
        callApp = try container.decodeIfPresent(String.self, forKey: .callApp)
        cleanup = try container.decodeIfPresent(HushrelayMeetingCleanup.self, forKey: .cleanup) ?? .unknown
        speakers = try container.decodeIfPresent([HushrelayMeetingSpeaker].self, forKey: .speakers) ?? []
        segments = try container.decodeIfPresent([HushrelayMeetingSegment].self, forKey: .segments) ?? []
        summarizer = try container.decodeIfPresent(HushrelayMeetingSummarizer.self, forKey: .summarizer)
            ?? HushrelayMeetingSummarizer(engine: .none)
        summary = try container.decodeIfPresent(HushrelayMeetingSummary.self, forKey: .summary)
        chapters = try container.decodeIfPresent([HushrelayMeetingChapter].self, forKey: .chapters) ?? []
        chaptersRefined = try container.decodeIfPresent(Bool.self, forKey: .chaptersRefined) ?? false
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        moments = try container.decodeIfPresent([HushrelayMeetingMoment].self, forKey: .moments) ?? []
        templateName = try container.decodeIfPresent(String.self, forKey: .templateName)
    }
}

/// A file that was read: the meeting, cleaned, and what was skipped.
nonisolated struct HushrelayMeetingFile: Equatable, Sendable {
    var version = 1
    /// `madeBy`: the file's claim, shown, never trusted.
    var madeBy = HushrelayMeetingMadeBy()
    var meeting: HushrelayMeeting
    var skipped: [HushrelayMeetingSkip] = []

    var isNewerVersion: Bool { version > HushrelayMeetingReader.version }
}

nonisolated enum HushrelayMeetingReadResult: Equatable, Sendable {
    case refused(HushrelayMeetingRefusal)
    case read(HushrelayMeetingFile)
}
