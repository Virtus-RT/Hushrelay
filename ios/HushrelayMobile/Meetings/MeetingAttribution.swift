import Foundation

/// A next step as the model gives it for a transcript with speakers: an owner that can only be a
/// legend letter or `unassigned`, and the L number of the line that commits it.
nonisolated struct MeetingCitedStep: Equatable, Sendable {
    var text: String
    var owner: String
    var line: Int
}

/// What the model wrote about one stretch of a meeting whose lines have speakers, before any owner is
/// checked against the transcript.
nonisolated struct MeetingAttributedNotes: Equatable, Sendable {
    var topic: String
    var summary: String
    var decisions: [String]
    var nextSteps: [MeetingCitedStep]
}

/// Speaker-attributed notes: the transcript as `L# [mm:ss] A: text` with a legend, and owners checked in
/// code so the model can never give a next step to someone who did not say or hear it.
nonisolated enum MeetingAttribution {
    /// What the line prefix (`L12 [04:05] A: `) costs a stretch, in tokens: a model cuts its digits
    /// and brackets finely. The legend and the stricter schema come out of the budget itself.
    static let lineOverhead = 10

    /// `mm:ss` from the start of the meeting; minutes run past 59.
    static func timestamp(_ ms: Int) -> String {
        let seconds = max(0, ms) / 1000
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    /// The stretch as the model reads it: one numbered line each, `L1 [00:05] A: text`, a bookmarked
    /// line's text starred.
    static func transcript(_ lines: [MeetingLine], legend: MeetingSpeakerLegend) -> String {
        lines.enumerated().map { index, line in
            "L\(index + 1) [\(timestamp(line.startMs))] \(legend.letter(for: line.speaker)): \(line.prompt)"
        }.joined(separator: "\n")
    }

    /// The model's notes with every owner checked against `lines`: an owner stays only when the cited line
    /// exists and its speaker is that owner, or names that owner (they were addressed). Otherwise the next
    /// step stays, unassigned.
    static func verified(_ notes: MeetingAttributedNotes, lines: [MeetingLine], legend: MeetingSpeakerLegend) -> MeetingChunkNotes {
        MeetingChunkNotes(
            topic: notes.topic,
            summary: notes.summary,
            decisions: notes.decisions,
            nextSteps: notes.nextSteps.map { step in
                HushrelayMeetingNextStep(text: step.text, owner: verifiedOwner(step, lines: lines, legend: legend))
            }
        )
    }

    /// The owner's label when line `step.line` bears it out, else nil.
    static func verifiedOwner(_ step: MeetingCitedStep, lines: [MeetingLine], legend: MeetingSpeakerLegend) -> String? {
        guard step.owner != MeetingSpeakerLegend.unassigned,
              let entry = legend.entry(letter: step.owner),
              lines.indices.contains(step.line - 1) else { return nil }
        let line = lines[step.line - 1]
        if line.speaker == entry.voiceID { return entry.label }
        if let name = entry.name, addresses(line.text, name: name) { return entry.label }
        return nil
    }

    /// Whether `text` names `name`, or its first word, as a whole word, ignoring case and accents.
    static func addresses(_ text: String, name: String) -> Bool {
        let fold = { (string: String) in string.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let text = fold(text)
        let first = name.split(separator: " ").first.map(String.init) ?? name
        return [name, first].contains { candidate in
            guard candidate.count >= 2 else { return false }
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: fold(candidate)) + "(?![\\p{L}\\p{N}])"
            return text.range(of: pattern, options: .regularExpression) != nil
        }
    }
}
