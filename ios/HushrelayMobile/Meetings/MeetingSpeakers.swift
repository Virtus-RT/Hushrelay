import Foundation

/// One voice told apart in a meeting: a number, and the name or "This is me" the person gave it. Labels
/// only: no voice print is ever part of it (`MeetingDiarizer` keeps those in RAM and zeroes them).
nonisolated struct MeetingVoice: Codable, Equatable, Identifiable, Sendable {
    /// `s1`, `s2`…: the file's speaker id.
    var id: String
    var number: Int
    /// A confirmed name (`HushrelayMeetingSpeakerName`), never `You` or `Speaker 2`.
    var name: String?
    /// The person who recorded the meeting, from one tap on "This is me".
    var isRecorder = false

    init(number: Int, name: String? = nil, isRecorder: Bool = false) {
        id = MeetingVoices.id(for: number)
        self.number = number
        self.name = name
        self.isRecorder = isRecorder
    }

    /// What the meeting shows for this voice.
    var label: String {
        switch (name, isRecorder) {
        case let (name?, true): String(localized: "\(name) (you)")
        case let (name?, false): name
        case (nil, true): String(localized: "You")
        case (nil, false): String(localized: "Speaker \(number)")
        }
    }
}

/// The voices of a meeting, applied to its lines: live, again at Stop, and when the person names one.
nonisolated enum MeetingVoices {
    static func id(for number: Int) -> String { "s\(number)" }

    /// The voices worth showing: two or more, or any the person named or marked as theirs.
    static func shown(_ stored: StoredMeeting) -> [MeetingVoice] {
        let voices = stored.voices.sorted { $0.number < $1.number }
        return voices.count >= 2 || voices.contains(where: { $0.name != nil || $0.isRecorder }) ? voices : []
    }

    /// The voice line `segment` was given while recording, or none.
    static func applyLive(_ number: Int?, segment: Int, to stored: inout StoredMeeting) {
        guard stored.meeting.segments.indices.contains(segment) else { return }
        guard let number else {
            stored.meeting.segments[segment].speaker = nil
            return
        }
        if !stored.voices.contains(where: { $0.number == number }) {
            stored.voices.append(MeetingVoice(number: number))
        }
        stored.meeting.segments[segment].speaker = id(for: number)
    }

    /// Stop's labels onto every line. A voice keeps the name or "This is me" given to the live voice it
    /// shares the most lines with, so a name chosen while recording survives the final pass.
    static func apply(_ result: MeetingDiarizer.Result, to stored: inout StoredMeeting) {
        var overlap: [Int: [String: Int]] = [:]
        for (segment, number) in result.voices {
            guard let number, stored.meeting.segments.indices.contains(segment),
                  let previous = stored.meeting.segments[segment].speaker else { continue }
            overlap[number, default: [:]][previous, default: 0] += 1
        }
        let pairs = overlap.flatMap { number, counts in counts.map { (number, $0.key, $0.value) } }
            .sorted { ($0.2, $1.0, $1.1) > ($1.2, $0.0, $0.1) }
        var carried: [Int: MeetingVoice] = [:]
        var used: Set<String> = []
        for (number, previous, _) in pairs where carried[number] == nil && !used.contains(previous) {
            if let voice = stored.voices.first(where: { $0.id == previous }) {
                carried[number] = voice
                used.insert(previous)
            }
        }
        stored.voices = result.voiceCount < 2 ? [] : (1...result.voiceCount).map { number in
            MeetingVoice(number: number, name: carried[number]?.name, isRecorder: carried[number]?.isRecorder ?? false)
        }
        for index in stored.meeting.segments.indices {
            let number = result.voices[index] ?? nil
            stored.meeting.segments[index].speaker = result.voiceCount < 2 ? nil : number.map(id(for:))
        }
        syncSpeakers(&stored)
    }

    /// "This is me" on voice `id`; nil means nobody. One voice at most is the person who recorded.
    static func markRecorder(_ id: String?, in stored: inout StoredMeeting) {
        let before = labels(stored)
        for index in stored.voices.indices { stored.voices[index].isRecorder = stored.voices[index].id == id }
        relabelOwners(from: before, in: &stored)
    }

    /// Names voice `id`. An empty `text` clears the name; a reserved label (`You`, `Speaker 2`) or a name
    /// with nothing usable is refused and returns false.
    @discardableResult
    static func rename(_ id: String, to text: String, in stored: inout StoredMeeting) -> Bool {
        guard let index = stored.voices.firstIndex(where: { $0.id == id }) else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let name: String?
        if trimmed.isEmpty {
            name = nil
        } else if let confirmed = HushrelayMeetingSpeakerName.parse(trimmed) {
            name = confirmed
        } else {
            return false
        }
        let before = labels(stored)
        stored.voices[index].name = name
        relabelOwners(from: before, in: &stored)
        syncSpeakers(&stored)
        return true
    }

    /// The file's `speakers`: only voices with a confirmed name.
    static func syncSpeakers(_ stored: inout StoredMeeting) {
        stored.meeting.speakers = stored.voices.sorted { $0.number < $1.number }.compactMap { voice in
            voice.name.map { HushrelayMeetingSpeaker(id: voice.id, name: $0) }
        }
    }

    /// The meeting as a file carries it: a line keeps its speaker only when that speaker has a confirmed
    /// name, and a next-step owner keeps only a confirmed name (never a reserved or anonymous label like
    /// "You" or "Speaker 2"), so an anonymous voice never reaches the file (version 1 has no place for one).
    static func exportable(_ meeting: HushrelayMeeting) -> HushrelayMeeting {
        var meeting = meeting
        let named = Set(meeting.speakers.map(\.id))
        for index in meeting.segments.indices where meeting.segments[index].speaker.map({ !named.contains($0) }) ?? false {
            meeting.segments[index].speaker = nil
        }
        if var summary = meeting.summary {
            let confirmedNames = meeting.speakers.map(\.name)
            for index in summary.nextSteps.indices {
                guard let owner = summary.nextSteps[index].owner else { continue }
                if let exact = confirmedNames.first(where: { $0 == owner }) {
                    summary.nextSteps[index].owner = exact
                } else if let prefix = confirmedNames.first(where: { owner.hasPrefix("\($0) (") }) {
                    summary.nextSteps[index].owner = prefix
                } else if HushrelayMeetingSpeakerName.parse(owner) == nil {
                    summary.nextSteps[index].owner = nil
                }
            }
            meeting.summary = summary
        }
        return meeting
    }

    private static func labels(_ stored: StoredMeeting) -> [String: String] {
        Dictionary(uniqueKeysWithValues: stored.voices.map { ($0.id, $0.label) })
    }

    /// A next step's owner written as a voice's label follows that voice's new label.
    private static func relabelOwners(from before: [String: String], in stored: inout StoredMeeting) {
        guard var summary = stored.meeting.summary else { return }
        let after = labels(stored)
        for index in summary.nextSteps.indices {
            guard let owner = summary.nextSteps[index].owner,
                  let id = before.first(where: { $0.value == owner })?.key,
                  let label = after[id] else { continue }
            summary.nextSteps[index].owner = String(label.prefix(HushrelayMeetingReader.Limit.owner))
        }
        stored.meeting.summary = summary
    }
}

/// The speakers as the model is told them: a letter for each voice (`A`, `B`…), what is known about it,
/// `?` for a line nobody could be sure of, and `unassigned` for an owner nobody can be shown to be.
nonisolated struct MeetingSpeakerLegend: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        /// `A`, `B`…
        var letter: String
        var voiceID: String
        /// The label a verified owner is stored as.
        var label: String
        var name: String?
        var isRecorder: Bool
    }

    static let unassigned = "unassigned"
    static let unknown = "?"

    var entries: [Entry]

    init(voices: [MeetingVoice]) {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        entries = voices.sorted { $0.number < $1.number }.prefix(letters.count).enumerated().map { index, voice in
            Entry(letter: String(letters[index]), voiceID: voice.id, label: voice.label, name: voice.name, isRecorder: voice.isRecorder)
        }
    }

    var isEmpty: Bool { entries.isEmpty }
    /// What an owner may be: a letter, or `unassigned`.
    var ownerChoices: [String] { entries.map(\.letter) + [Self.unassigned] }

    func letter(for voiceID: String?) -> String {
        entries.first { $0.voiceID == voiceID }?.letter ?? Self.unknown
    }

    func entry(letter: String) -> Entry? {
        entries.first { $0.letter == letter }
    }

    /// The legend lines for the model's instructions.
    var description: String {
        var lines = entries.map { entry -> String in
            switch (entry.name, entry.isRecorder) {
            case let (name?, true): "\(entry.letter) is \(name), who recorded this meeting."
            case let (name?, false): "\(entry.letter) is \(name)."
            case (nil, true): "\(entry.letter) is the person who recorded this meeting; their name is not known."
            case (nil, false): "\(entry.letter) is a participant whose name is not known."
            }
        }
        lines.append("\(Self.unknown) is a line whose speaker could not be told apart.")
        return lines.joined(separator: "\n")
    }
}
