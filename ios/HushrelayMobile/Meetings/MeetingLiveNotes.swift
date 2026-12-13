import Foundation

/// Live chapters while a meeting records: the Mac's two-pass chaptering (`src/meeting/chapters.rs`). The
/// first topic opens the first chapter at the start; later, a topic that departs from the current chapter
/// opens a new one only when the next pass departs too and the current chapter has lasted 90 s.
nonisolated struct MeetingLiveChapters: Equatable, Sendable {
    static let minChapterMs = 90_000
    /// A name sharing more than this share of its words with the names heard in the current chapter is the same topic.
    static let sameTopicOverlap: Float = 0.5
    static let heardTopics = 3
    static let maxChapters = 24
    static let maxTopicWords = 6
    static let maxSummaryCharacters = 160

    private(set) var chapters: [HushrelayMeetingChapter] = []
    /// The latest names reported while the current chapter was current.
    private var heard: [String] = []
    /// A different topic heard on the last pass, opened when the next pass departs too.
    private var pending: HushrelayMeetingChapter?
    /// The meeting time through which the transcript has been read.
    private(set) var coveredMs = 0
    private(set) var passes = 0

    /// Folds one pass over the lines from `startMs` to `endMs` in, and says whether the chapters changed.
    @discardableResult
    mutating func merge(topic: String, summary: String, startMs: Int, endMs: Int) -> Bool {
        let title = Self.cleanTopic(topic)
        let summary = Self.cleanSummary(summary)
        var changed = false
        if HushrelayWordsText.hasLetterOrDigit(title) {
            if chapters.isEmpty {
                open(HushrelayMeetingChapter(title: title, summary: summary, startMs: 0))
                changed = true
            } else if Self.overlap(title, heard) > Self.sameTopicOverlap {
                remember(title)
                pending = nil
            } else {
                let currentStart = chapters.last?.startMs ?? 0
                if let waiting = pending, chapters.count < Self.maxChapters, waiting.startMs >= currentStart + Self.minChapterMs {
                    // A pass naming yet another topic still confirms the current chapter ended.
                    let continues = Self.overlap(title, [waiting.title]) > Self.sameTopicOverlap
                    open(waiting)
                    if continues {
                        remember(title)
                    } else {
                        pending = HushrelayMeetingChapter(title: title, summary: summary, startMs: startMs)
                    }
                    changed = true
                } else {
                    pending = HushrelayMeetingChapter(title: title, summary: summary, startMs: startMs)
                }
            }
        }
        read(throughMs: endMs)
        return changed
    }

    /// Counts lines as read without a decision, as for a refused passage.
    mutating func read(throughMs endMs: Int) {
        coveredMs = max(coveredMs, endMs)
        passes += 1
    }

    /// At Stop, opens a departure still waiting for its second pass. Returns whether it did.
    @discardableResult
    mutating func close() -> Bool {
        let currentStart = chapters.last?.startMs ?? 0
        guard let waiting = pending, !chapters.isEmpty, chapters.count < Self.maxChapters,
              waiting.startMs >= currentStart + Self.minChapterMs else {
            pending = nil
            return false
        }
        open(waiting)
        return true
    }

    private mutating func open(_ chapter: HushrelayMeetingChapter) {
        heard = [chapter.title]
        chapters.append(chapter)
        pending = nil
    }

    private mutating func remember(_ title: String) {
        heard.append(title)
        if heard.count > Self.heardTopics { heard.removeFirst(heard.count - Self.heardTopics) }
    }

    // MARK: Words

    static let stopWords: Set<String> = [
        "the", "and", "for", "with", "about", "from", "that", "this", "into", "their", "our", "your", "are", "was",
        "will", "its", "discussion", "talk", "meeting", "review", "update",
    ]

    /// The share of `title`'s words found in `names`; a name without content words counts as entirely known.
    static func overlap(_ title: String, _ names: [String]) -> Float {
        let words = contentWords(title)
        guard !words.isEmpty else { return 1 }
        let known = names.reduce(into: Set<String>()) { $0.formUnion(contentWords($1)) }
        return Float(words.intersection(known).count) / Float(words.count)
    }

    static func contentWords(_ text: String) -> Set<String> {
        let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return Set(words.filter { $0.count >= 3 }.map { word -> String in
            let lower = word.lowercased()
            return lower.hasSuffix("s") && lower.count > 3 ? String(lower.dropLast()) : lower
        }.filter { !stopWords.contains($0) })
    }

    static func cleanTopic(_ topic: String) -> String {
        let words = HushrelayWordsText.cleanLine(topic).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”.")).split(separator: " ")
        return String(words.prefix(maxTopicWords).joined(separator: " ").prefix(HushrelayMeetingReader.Limit.chapterTitle))
    }

    static func cleanSummary(_ summary: String) -> String {
        let text = HushrelayWordsText.cleanLine(summary).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
        guard text.count > maxSummaryCharacters else { return text }
        let cut = text.prefix(maxSummaryCharacters)
        let words = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return words.trimmingCharacters(in: CharacterSet(charactersIn: ",;:.")) + "…"
    }
}

/// What lets the model run now: the app on screen, the iPhone cool, and Low Power Mode off. A meeting
/// usually runs with the phone locked, where requests are rate-limited, so live notes run only in the
/// foreground and catch up when the app returns.
nonisolated struct MeetingLiveConditions: Equatable, Sendable {
    var isForeground: Bool
    var thermal: ProcessInfo.ThermalState
    var isLowPower: Bool

    var allowsModel: Bool { pauseReason == nil }

    /// Why live notes wait, in words; nil when they can run.
    var pauseReason: String? {
        if !isForeground { return String(localized: "Live notes pause while Hushrelay is in the background and catch up when you return.") }
        if thermal == .serious || thermal == .critical { return String(localized: "Live notes pause while the iPhone is hot.") }
        if isLowPower { return String(localized: "Live notes pause in Low Power Mode.") }
        return nil
    }
}

/// When a live pass runs: enough new meeting time and words, conditions that allow the model, within an
/// hourly budget, with failures backing off by a minute of meeting time each (the Mac's `PassPlan`).
nonisolated struct MeetingLivePlan: Equatable, Sendable {
    static let passIntervalMs = 180_000
    static let minNewWords = 40
    static let retryMs = 60_000
    static let maxRetryMs = 5 * 60_000
    /// About 1,200 tokens of new transcript per pass; older backlog is skipped.
    static let promptCharacters = 3_600
    /// At most this many passes in any hour of meeting time.
    static let passesPerHour = 24

    private var retryAtMs = 0
    private var failures = 0
    private var passTimes: [Int] = []

    func due(coveredMs: Int, timelineMs: Int, freshWords: Int, conditions: MeetingLiveConditions) -> Bool {
        conditions.allowsModel
            && timelineMs >= retryAtMs
            && freshWords >= Self.minNewWords
            && timelineMs >= coveredMs + Self.passIntervalMs
            && passTimes.filter { $0 > timelineMs - 3_600_000 }.count < Self.passesPerHour
    }

    /// A pass that ran to an answer or a refusal. A pass cancelled by a pause is not recorded.
    mutating func record(succeeded: Bool, timelineMs: Int) {
        passTimes.append(timelineMs)
        if succeeded {
            failures = 0
            retryAtMs = 0
        } else {
            failures += 1
            retryAtMs = timelineMs + min(Self.retryMs * failures, Self.maxRetryMs)
        }
    }

    /// Words heard after `coveredMs`.
    static func freshWords(_ lines: [MeetingLine], coveredMs: Int) -> Int {
        lines.filter { $0.startMs >= coveredMs }.reduce(0) { $0 + $1.text.split(separator: " ").count }
    }

    /// The new lines one pass reads, newest kept when there are more than `maxCharacters`.
    static func window(_ lines: [MeetingLine], coveredMs: Int, maxCharacters: Int = promptCharacters)
        -> (transcript: String, startMs: Int)? {
        var picked: [MeetingLine] = []
        var size = 0
        for line in lines.reversed() where line.startMs >= coveredMs {
            guard size + line.text.count + 1 <= maxCharacters || picked.isEmpty else { break }
            picked.insert(line, at: 0)
            size += line.text.count + 1
        }
        guard let first = picked.first else { return nil }
        return (picked.map { String($0.text.prefix(maxCharacters)) }.joined(separator: "\n"), first.startMs)
    }
}

/// What the live view shows: chapters so far, and the decisions and next steps heard so far. Next steps
/// carry no owner live: owners are checked against the transcript only after Stop.
nonisolated struct MeetingLiveNotes: Equatable, Sendable {
    var chapters = MeetingLiveChapters()
    var decisions: [String] = []
    var nextSteps: [HushrelayMeetingNextStep] = []
    /// Why live notes are not running now, in words.
    var status: String?

    mutating func absorb(_ notes: MeetingChunkNotes, startMs: Int, endMs: Int) {
        chapters.merge(topic: notes.topic, summary: notes.summary, startMs: startMs, endMs: endMs)
        decisions = MeetingSummarizer.unique(decisions + notes.decisions, limit: HushrelayMeetingReader.Limit.items)
        let steps = notes.nextSteps.map { HushrelayMeetingNextStep(text: $0.text, owner: nil) }
        nextSteps = MeetingSummarizer.uniqueSteps(nextSteps + steps, limit: HushrelayMeetingReader.Limit.items)
    }
}
