import Foundation

/// One heard line of a meeting, as the summarizer reads it: the cleaned words, when they began, the
/// voice that said them (`s1`) when speakers were told apart, and whether the person bookmarked that moment.
nonisolated struct MeetingLine: Equatable, Sendable {
    var startMs: Int
    var text: String
    var speaker: String?
    var bookmarked = false

    init(startMs: Int, text: String, speaker: String? = nil, bookmarked: Bool = false) {
        self.startMs = startMs
        self.text = text
        self.speaker = speaker
        self.bookmarked = bookmarked
    }

    /// The line as the model reads it: a bookmarked line starts with a star the instructions explain.
    var prompt: String { bookmarked ? "★ " + text : text }
}

/// What the model wrote about one stretch of a meeting.
nonisolated struct MeetingChunkNotes: Equatable, Sendable {
    var topic: String
    var summary: String
    var decisions: [String]
    var nextSteps: [HushrelayMeetingNextStep]
}

/// Why a model call gave nothing, by what the summarizer does next.
nonisolated enum MeetingModelError: Error, Equatable, Sendable {
    /// The text didn't fit the model's context: the stretch is cut in two and read again.
    case tooLong
    /// The model declined this text (a guardrail or a refusal): the rest of the meeting is still read.
    case refused
    /// The model can't answer now (busy, rate-limited in the background, not downloaded): the
    /// whole summary waits and is written later.
    case unavailable
}

/// How many tokens of meeting text one call may carry, after the instructions, the answer's
/// shape and room for the answer.
nonisolated struct MeetingTokenBudget: Equatable, Sendable {
    var notesInput: Int
    var foldInput: Int

    /// Apple's on-device model before iOS 26.4 says its context size but can't count tokens:
    /// 4,096 tokens, less the instructions, the notes' schema and the answer.
    static let fallback = MeetingTokenBudget(notesInput: 2_400, foldInput: 2_800)
}

/// The model's side of the summary: one call per stretch of the meeting (map), then calls that
/// fold the stretches' summaries into one (reduce). `AppleMeetingNotes` is the only
/// implementation: Apple's on-device model. There is no other, and none that leaves the iPhone.
protocol MeetingNotesGenerating: Sendable {
    /// How the notes are written: a preset or a saved prompt.
    var template: MeetingTemplate { get }
    /// The budget for lines read plainly, or with speakers from `legend`.
    func budget(legend: MeetingSpeakerLegend?) async -> MeetingTokenBudget
    /// The tokens `text` takes in this model.
    func tokens(in text: String) async -> Int
    /// Notes on `transcript`, lines that fit `budget(legend: nil).notesInput`. Throws `MeetingModelError`.
    func notes(forTranscript transcript: String) async throws -> MeetingChunkNotes
    /// One summary of `notes`, the summaries of earlier stretches in order. Throws `MeetingModelError`.
    func summary(ofNotes notes: String) async throws -> String
    /// Notes on `transcript`, lines `L1`… with speakers from `legend`; each next step's owner is a legend
    /// letter or `unassigned`, and cites the line that commits it. Owners are checked afterwards.
    func attributedNotes(forTranscript transcript: String, legend: MeetingSpeakerLegend, lineCount: Int) async throws
        -> MeetingAttributedNotes
}

extension MeetingNotesGenerating {
    var template: MeetingTemplate { .general }
    func budget(legend: MeetingSpeakerLegend?) async -> MeetingTokenBudget { .fallback }
    func tokens(in text: String) async -> Int { MeetingTokenEstimate.tokens(in: text) }
}

/// A token count that never undercounts by much, for a model that can't count its own: a
/// character of a script written without spaces (Chinese, Japanese, Korean, Thai) is a token,
/// other letters about a third of one.
nonisolated enum MeetingTokenEstimate {
    static func tokens(in text: String) -> Int {
        var dense = 0
        var other = 0
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace { other += 1; continue }
            switch scalar.value {
            case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1100...0x11FF, 0x2E80...0x9FFF, 0xA000...0xD7FF,
                 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x3FFFF:
                dense += 1
            case 0..<0x80:
                other += 1
            default:
                // Other scripts (Cyrillic, Greek, Arabic, Devanagari) cut into shorter tokens than English.
                other += 2
            }
        }
        return dense + (other + 2) / 3
    }
}

nonisolated struct MeetingSummarization: Equatable, Sendable {
    var summary: HushrelayMeetingSummary
    var chapters: [HushrelayMeetingChapter]
}

/// What came of summarizing a meeting.
nonisolated enum MeetingSummaryOutcome: Equatable, Sendable {
    case summarized(MeetingSummarization)
    /// Too little speech, or the model gave nothing usable for any of it.
    case nothing
    /// The model couldn't answer now or the work was stopped: try again later.
    case deferred
}

/// Summarizes a meeting of any length with a model whose context is small: the transcript is cut
/// into stretches that fit the model's token budget, each stretch is read (map), and their
/// summaries are folded together until one fits (reduce). A stretch the model says is too long is
/// cut in two and read again. Decisions and next steps come from the stretches themselves, so no
/// fold can drop one. Nothing leaves this iPhone.
nonisolated struct MeetingSummarizer: Sendable {
    /// Less speech than this isn't worth a summary.
    static let minimumCharacters = 60
    static let maxFolds = 8
    /// How many times a stretch the model says is too long is halved before it is skipped.
    static let maxSplits = 3

    let generator: any MeetingNotesGenerating
    /// The meeting's speakers; with one, lines are read with who said them and owners are checked.
    var legend: MeetingSpeakerLegend?
    var progress: (@Sendable (Double) -> Void)?

    init(
        generator: any MeetingNotesGenerating,
        legend: MeetingSpeakerLegend? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) {
        self.generator = generator
        self.legend = legend
        self.progress = progress
    }

    func summarize(_ lines: [MeetingLine], now: Date = Date()) async -> MeetingSummaryOutcome {
        let lines = lines.filter { HushrelayWordsText.hasLetterOrDigit($0.text) }
        guard lines.reduce(0, { $0 + $1.text.count }) >= Self.minimumCharacters else { return .nothing }

        let legend = legend.flatMap { legend in
            !legend.isEmpty && lines.contains(where: { $0.speaker != nil }) ? legend : nil
        }
        let budget = await generator.budget(legend: legend)
        let stretches = Self.stretches(of: lines, maxTokens: budget.notesInput, overhead: legend == nil ? 0 : MeetingAttribution.lineOverhead)
        var notes: [(MeetingChunkNotes, startMs: Int)] = []
        var skippedAny = false
        for (index, stretch) in stretches.enumerated() {
            guard !Task.isCancelled else { return .deferred }
            do {
                notes += try await read(stretch, legend: legend, budget: budget.notesInput, splits: Self.maxSplits, skippedAny: &skippedAny)
            } catch {
                return .deferred
            }
            progress?(Double(index + 1) / Double(stretches.count + 1))
        }
        guard !notes.isEmpty else { return .nothing }

        var summary = HushrelayMeetingSummary()
        let text: String
        do {
            text = try await fold(notes.map(\.0.summary), budget: budget.foldInput, skippedAny: &skippedAny)
        } catch {
            return .deferred
        }
        progress?(1)
        summary.text = String(text.prefix(HushrelayMeetingReader.Limit.summaryText))
        summary.decisions = Self.unique(notes.flatMap { $0.0.decisions }, limit: HushrelayMeetingReader.Limit.items)
        summary.nextSteps = Self.uniqueSteps(notes.flatMap { $0.0.nextSteps }, limit: HushrelayMeetingReader.Limit.items)
        summary.generatedAtMs = Int(now.timeIntervalSince1970 * 1000)
        summary.excerpted = skippedAny
        guard HushrelayWordsText.hasLetterOrDigit(summary.text) else { return .nothing }
        // One stretch is one topic: chapters are for meetings long enough to have several.
        let chapters = notes.count > 1 ? Self.chapters(from: notes) : []
        return .summarized(MeetingSummarization(summary: summary, chapters: chapters))
    }

    /// Notes for one stretch. A stretch over budget by the model's own count, or one the model
    /// says is too long, is halved and each half read. Throws only when the model is unavailable.
    private func read(
        _ stretch: [MeetingLine], legend: MeetingSpeakerLegend?, budget: Int, splits: Int, skippedAny: inout Bool
    ) async throws -> [(MeetingChunkNotes, startMs: Int)] {
        let transcript = legend.map { MeetingAttribution.transcript(stretch, legend: $0) }
            ?? stretch.map(\.prompt).joined(separator: "\n")
        var tooLong = await generator.tokens(in: transcript) > budget
        if !tooLong {
            do {
                let result = try await notes(stretch, transcript: transcript, legend: legend)
                guard HushrelayWordsText.hasLetterOrDigit(result.summary) else {
                    skippedAny = true
                    return []
                }
                return [(result, stretch[0].startMs)]
            } catch MeetingModelError.tooLong {
                tooLong = true
            } catch MeetingModelError.unavailable {
                throw MeetingModelError.unavailable
            } catch {
                // A call cut off by the end of background time is not a refusal: the summary waits.
                if Task.isCancelled { throw MeetingModelError.unavailable }
                skippedAny = true
                return []
            }
        }
        guard splits > 0, let halves = Self.halves(of: stretch) else {
            skippedAny = true
            return []
        }
        guard !Task.isCancelled else { throw MeetingModelError.unavailable }
        let first = try await read(halves.0, legend: legend, budget: budget, splits: splits - 1, skippedAny: &skippedAny)
        let second = try await read(halves.1, legend: legend, budget: budget, splits: splits - 1, skippedAny: &skippedAny)
        return first + second
    }

    /// One stretch's notes: with speakers, owners checked against the cited line.
    private func notes(_ stretch: [MeetingLine], transcript: String, legend: MeetingSpeakerLegend?) async throws -> MeetingChunkNotes {
        guard let legend else { return try await generator.notes(forTranscript: transcript) }
        let raw = try await generator.attributedNotes(forTranscript: transcript, legend: legend, lineCount: stretch.count)
        return MeetingAttribution.verified(raw, lines: stretch, legend: legend)
    }

    /// Folds summaries into one; when a fold fails the rest are joined as they are, and the
    /// summary says it is from an excerpt.
    private func fold(_ summaries: [String], budget: Int, skippedAny: inout Bool) async throws -> String {
        var level = summaries
        for _ in 0..<Self.maxFolds {
            if level.count == 1 { return level[0] }
            let joined = level.joined(separator: "\n")
            if await generator.tokens(in: joined) <= budget {
                if let one = try await foldOnce(joined) { return one }
                skippedAny = true
                return joined
            }
            var next: [String] = []
            for group in Self.groups(level, maxTokens: budget) {
                let text = group.joined(separator: "\n")
                if group.count == 1 {
                    next.append(text)
                } else if let one = try await foldOnce(text) {
                    next.append(one)
                } else {
                    skippedAny = true
                    next.append(Self.prefix(of: text, maxTokens: budget / 2))
                }
            }
            // A fold that shrinks nothing would never end.
            if next.count >= level.count { level = next; break }
            level = next
        }
        skippedAny = true
        return Self.prefix(of: level.joined(separator: "\n"), maxTokens: budget)
    }

    private func foldOnce(_ text: String) async throws -> String? {
        do {
            let one = try await generator.summary(ofNotes: text)
            return HushrelayWordsText.hasLetterOrDigit(one) ? one : nil
        } catch MeetingModelError.unavailable {
            throw MeetingModelError.unavailable
        } catch {
            if Task.isCancelled { throw MeetingModelError.unavailable }
            return nil
        }
    }

    // MARK: Pieces

    /// Consecutive lines in stretches of at most `maxTokens` (estimated); a line longer than that
    /// is a stretch of its own, cut. `overhead` is what each line's prefix adds to it, in tokens.
    static func stretches(of lines: [MeetingLine], maxTokens: Int, overhead: Int = 0) -> [[MeetingLine]] {
        var stretches: [[MeetingLine]] = []
        var current: [MeetingLine] = []
        var size = 0
        for var line in lines {
            var cost = MeetingTokenEstimate.tokens(in: line.prompt) + overhead + 1
            if cost > maxTokens {
                line.text = prefix(of: line.text, maxTokens: max(1, maxTokens - overhead - 2))
                cost = MeetingTokenEstimate.tokens(in: line.prompt) + overhead + 1
            }
            if size + cost > maxTokens, !current.isEmpty {
                stretches.append(current)
                current = []
                size = 0
            }
            current.append(line)
            size += cost
        }
        if !current.isEmpty { stretches.append(current) }
        return stretches
    }

    /// A stretch cut in two by its lines, or a single line cut in two by its characters.
    static func halves(of stretch: [MeetingLine]) -> ([MeetingLine], [MeetingLine])? {
        if stretch.count > 1 {
            let middle = stretch.count / 2
            return (Array(stretch[..<middle]), Array(stretch[middle...]))
        }
        guard let line = stretch.first, line.text.count > 1 else { return nil }
        let middle = line.text.index(line.text.startIndex, offsetBy: line.text.count / 2)
        var first = line
        var second = line
        first.text = String(line.text[..<middle])
        second.text = String(line.text[middle...])
        return ([first], [second])
    }

    /// Consecutive strings in groups of at most `maxTokens` (estimated).
    static func groups(_ items: [String], maxTokens: Int) -> [[String]] {
        var groups: [[String]] = []
        var current: [String] = []
        var size = 0
        for item in items {
            let cost = MeetingTokenEstimate.tokens(in: item) + 1
            if size + cost > maxTokens, !current.isEmpty {
                groups.append(current)
                current = []
                size = 0
            }
            current.append(item)
            size += cost
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    /// The longest start of `text` whose estimate fits `maxTokens`.
    static func prefix(of text: String, maxTokens: Int) -> String {
        guard MeetingTokenEstimate.tokens(in: text) > maxTokens else { return text }
        var low = 0
        var high = text.count
        while low < high {
            let middle = (low + high + 1) / 2
            if MeetingTokenEstimate.tokens(in: String(text.prefix(middle))) <= maxTokens { low = middle } else { high = middle - 1 }
        }
        return String(text.prefix(low))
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
