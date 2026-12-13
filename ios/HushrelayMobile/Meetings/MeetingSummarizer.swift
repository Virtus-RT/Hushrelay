import Foundation

/// One heard line of a meeting, as the summarizer reads it: the cleaned words, when they began, and the
/// voice that said them (`s1`) when speakers were told apart.
nonisolated struct MeetingLine: Equatable, Sendable {
    var startMs: Int
    var text: String
    var speaker: String?

    init(startMs: Int, text: String, speaker: String? = nil) {
        self.startMs = startMs
        self.text = text
        self.speaker = speaker
    }
}

/// What the model wrote about one stretch of a meeting.
nonisolated struct MeetingChunkNotes: Equatable, Sendable {
    var topic: String
    var summary: String
    var decisions: [String]
    var nextSteps: [HushrelayMeetingNextStep]
}

/// The model's side of the summary: one call per stretch of the meeting (map), then calls that
/// fold the stretches' summaries into one (reduce). `AppleMeetingNotes` is the only
/// implementation: Apple's on-device model. There is no other, and none that leaves the iPhone.
protocol MeetingNotesGenerating: Sendable {
    /// Notes on `transcript`, a few thousand characters of lines.
    func notes(forTranscript transcript: String) async throws -> MeetingChunkNotes
    /// One summary of `notes`, the summaries of earlier stretches in order.
    func summary(ofNotes notes: String) async throws -> String
    /// Notes on `transcript`, lines `L1`… with speakers from `legend`; each next step's owner is a legend
    /// letter or `unassigned`, and cites the line that commits it. Owners are checked afterwards.
    func attributedNotes(forTranscript transcript: String, legend: MeetingSpeakerLegend, lineCount: Int) async throws
        -> MeetingAttributedNotes
}

nonisolated struct MeetingSummarization: Equatable, Sendable {
    var summary: HushrelayMeetingSummary
    var chapters: [HushrelayMeetingChapter]
}

/// Summarizes a meeting of any length with a model whose context is small: the transcript is cut
/// into stretches that fit, each stretch is read (map), and their summaries are folded together
/// until one fits (reduce). Decisions and next steps come from the stretches themselves, so no
/// fold can drop one. Nothing leaves this iPhone.
nonisolated struct MeetingSummarizer: Sendable {
    /// What one call may be given, in characters: Apple's model reads 4,096 tokens in all, with its
    /// instructions and answer, and a token can be as short as one character in some languages.
    static let stretchCharacters = 4_000
    /// Less speech than this isn't worth a summary.
    static let minimumCharacters = 60
    static let maxFolds = 8

    let generator: any MeetingNotesGenerating
    /// The meeting's speakers; with one, lines are read with who said them and owners are checked.
    var legend: MeetingSpeakerLegend?

    /// nil when there is too little to summarize or the model gave nothing usable.
    func summarize(_ lines: [MeetingLine], now: Date = Date()) async -> MeetingSummarization? {
        let lines = lines.filter { HushrelayWordsText.hasLetterOrDigit($0.text) }
        guard lines.reduce(0, { $0 + $1.text.count }) >= Self.minimumCharacters else { return nil }

        let legend = legend.flatMap { legend in
            !legend.isEmpty && lines.contains(where: { $0.speaker != nil }) ? legend : nil
        }
        let stretches = legend == nil
            ? Self.stretches(of: lines, maxCharacters: Self.stretchCharacters)
            : Self.stretches(of: lines, maxCharacters: MeetingAttribution.stretchCharacters, overhead: MeetingAttribution.lineOverhead)
        var notes: [(MeetingChunkNotes, startMs: Int)] = []
        var skippedAny = false
        for stretch in stretches {
            guard !Task.isCancelled else { return nil }
            if let result = await stretchNotes(stretch, legend: legend), HushrelayWordsText.hasLetterOrDigit(result.summary) {
                notes.append((result, stretch[0].startMs))
            } else {
                skippedAny = true
            }
        }
        guard !notes.isEmpty else { return nil }

        var summary = HushrelayMeetingSummary()
        let text = await fold(notes.map(\.0.summary), skippedAny: &skippedAny)
        summary.text = String(text.prefix(HushrelayMeetingReader.Limit.summaryText))
        summary.decisions = Self.unique(notes.flatMap { $0.0.decisions }, limit: HushrelayMeetingReader.Limit.items)
        summary.nextSteps = Self.uniqueSteps(notes.flatMap { $0.0.nextSteps }, limit: HushrelayMeetingReader.Limit.items)
        summary.generatedAtMs = Int(now.timeIntervalSince1970 * 1000)
        summary.excerpted = skippedAny
        guard HushrelayWordsText.hasLetterOrDigit(summary.text) else { return nil }
        // One stretch is one topic: chapters are for meetings long enough to have several.
        let chapters = stretches.count > 1 ? Self.chapters(from: notes) : []
        return MeetingSummarization(summary: summary, chapters: chapters)
    }

    /// One stretch's notes: with speakers, owners checked against the cited line.
    private func stretchNotes(_ stretch: [MeetingLine], legend: MeetingSpeakerLegend?) async -> MeetingChunkNotes? {
        guard let legend else {
            return try? await generator.notes(forTranscript: stretch.map(\.text).joined(separator: "\n"))
        }
        let transcript = MeetingAttribution.transcript(stretch, legend: legend)
        guard let raw = try? await generator.attributedNotes(forTranscript: transcript, legend: legend, lineCount: stretch.count) else {
            return nil
        }
        return MeetingAttribution.verified(raw, lines: stretch, legend: legend)
    }

    /// Folds summaries into one; when a fold fails the rest are joined as they are, and the
    /// summary says it is from an excerpt.
    private func fold(_ summaries: [String], skippedAny: inout Bool) async -> String {
        var level = summaries
        for _ in 0..<Self.maxFolds {
            if level.count == 1 { return level[0] }
            let joined = level.joined(separator: "\n")
            if joined.count <= Self.stretchCharacters {
                if let one = try? await generator.summary(ofNotes: joined), HushrelayWordsText.hasLetterOrDigit(one) { return one }
                skippedAny = true
                return joined
            }
            var next: [String] = []
            for group in Self.groups(level, maxCharacters: Self.stretchCharacters) {
                let text = group.joined(separator: "\n")
                if group.count == 1 {
                    next.append(text)
                } else if let one = try? await generator.summary(ofNotes: text), HushrelayWordsText.hasLetterOrDigit(one) {
                    next.append(one)
                } else {
                    skippedAny = true
                    next.append(String(text.prefix(Self.stretchCharacters / 2)))
                }
            }
            // A fold that shrinks nothing would never end.
            if next.count >= level.count { level = next; break }
            level = next
        }
        skippedAny = true
        return String(level.joined(separator: "\n").prefix(Self.stretchCharacters))
    }

    // MARK: Pieces

    /// Consecutive lines in stretches of at most `maxCharacters`; a line longer than that is a stretch of its own, cut.
    /// `overhead` is what each line's prefix adds to it.
    static func stretches(of lines: [MeetingLine], maxCharacters: Int, overhead: Int = 0) -> [[MeetingLine]] {
        var stretches: [[MeetingLine]] = []
        var current: [MeetingLine] = []
        var size = 0
        let longest = max(1, maxCharacters - overhead)
        for var line in lines {
            if line.text.count > longest { line.text = String(line.text.prefix(longest)) }
            if size + line.text.count + overhead + 1 > maxCharacters, !current.isEmpty {
                stretches.append(current)
                current = []
                size = 0
            }
            current.append(line)
            size += line.text.count + overhead + 1
        }
        if !current.isEmpty { stretches.append(current) }
        return stretches
    }

    /// Consecutive strings in groups of at most `maxCharacters`.
    static func groups(_ items: [String], maxCharacters: Int) -> [[String]] {
        var groups: [[String]] = []
        var current: [String] = []
        var size = 0
        for item in items {
            if size + item.count + 1 > maxCharacters, !current.isEmpty {
                groups.append(current)
                current = []
                size = 0
            }
            current.append(item)
            size += item.count + 1
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    static func unique(_ items: [String], limit: Int) -> [String] {
        var keys: Set<String> = []
        var result: [String] = []
        for item in items {
            let text = HushrelayWordsText.cleanWrite(item).trimmingCharacters(in: .whitespacesAndNewlines)
            guard HushrelayWordsText.hasLetterOrDigit(text), keys.insert(HushrelayMeetingReader.bodyKey(text)).inserted else { continue }
            result.append(text)
            if result.count == limit { break }
        }
        return result
    }

    static func uniqueSteps(_ steps: [HushrelayMeetingNextStep], limit: Int) -> [HushrelayMeetingNextStep] {
        var keys: Set<String> = []
        var result: [HushrelayMeetingNextStep] = []
        for step in steps {
            let text = HushrelayWordsText.cleanWrite(step.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard HushrelayWordsText.hasLetterOrDigit(text), keys.insert(HushrelayMeetingReader.bodyKey(text)).inserted else { continue }
            let owner = step.owner.map(HushrelayWordsText.cleanLine).flatMap { $0.isEmpty ? nil : $0 }
            result.append(HushrelayMeetingNextStep(text: text, owner: owner))
            if result.count == limit { break }
        }
        return result
    }

    /// A chapter for each stretch with a topic, in time order; a topic that repeats the one before it joins it.
    static func chapters(from notes: [(MeetingChunkNotes, startMs: Int)]) -> [HushrelayMeetingChapter] {
        var chapters: [HushrelayMeetingChapter] = []
        for (note, startMs) in notes {
            let title = String(HushrelayWordsText.cleanLine(note.topic).prefix(HushrelayMeetingReader.Limit.chapterTitle))
            guard HushrelayWordsText.hasLetterOrDigit(title), startMs > (chapters.last?.startMs ?? -1) else { continue }
            if let last = chapters.last, HushrelayWordsText.key(last.title) == HushrelayWordsText.key(title) { continue }
            let summary = String(HushrelayWordsText.cleanLine(note.summary).prefix(HushrelayMeetingReader.Limit.chapterSummary))
            chapters.append(HushrelayMeetingChapter(title: title, summary: summary, startMs: startMs))
        }
        return chapters
    }
}
