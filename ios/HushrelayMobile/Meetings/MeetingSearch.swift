import Foundation

/// Labs › Search meetings: finds a meeting by its title, summary, transcript, speakers and tags, here in
/// Hushrelay only. Nothing goes to the system's search index (no Spotlight). The query matches literally,
/// ignoring case and accents, never as a pattern.
nonisolated enum MeetingSearch {
    enum Field: Equatable, Sendable {
        case title, summary, transcript, speaker, tag
    }

    /// The first place a meeting matches: which field, its text (shortened around the match) and where
    /// the query is in that text.
    struct Match: Equatable, Sendable {
        var field: Field
        var text: String
        var ranges: [Range<String.Index>]
        /// The line's start, for a transcript match.
        var atMs: Int?
    }

    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// nil when the meeting doesn't hold the query, or the query is only spaces.
    static func match(_ stored: StoredMeeting, query: String) -> Match? {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let meeting = stored.meeting
        if let match = found(stored.displayTitle, query, .title) { return match }
        let names = MeetingVoices.shown(stored).map(\.label) + meeting.speakers.map(\.name)
        for name in names { if let match = found(name, query, .speaker) { return match } }
        for tag in meeting.tags { if let match = found(tag, query, .tag) { return match } }
        if let summary = meeting.summary {
            for text in [summary.text] + summary.decisions + summary.nextSteps.map(\.text) {
                if let match = found(text, query, .summary) { return match }
            }
        }
        for segment in meeting.segments {
            // What the person reads first, then what was heard.
            for text in [segment.cleaned, segment.text] where !text.isEmpty {
                if var match = found(text, query, .transcript) {
                    match.atMs = segment.startMs
                    return match
                }
            }
        }
        return nil
    }

    /// The meetings that hold the query, in their order, each with its first match.
    static func results(_ meetings: [StoredMeeting], query: String) -> [(StoredMeeting, Match)] {
        meetings.compactMap { stored in match(stored, query: query).map { (stored, $0) } }
    }

    /// `text` around its first match, at most `context` characters before it, and every match in what is kept.
    static func found(_ text: String, _ query: String, _ field: Field, context: Int = 40) -> Match? {
        guard let first = text.range(of: query, options: options) else { return nil }
        let before = text.distance(from: text.startIndex, to: first.lowerBound)
        let kept = before > context ? "…" + String(text[text.index(first.lowerBound, offsetBy: -context)...]) : text
        var ranges: [Range<String.Index>] = []
        var from = kept.startIndex
        while let range = kept.range(of: query, options: options, range: from..<kept.endIndex) {
            ranges.append(range)
            from = range.upperBound
        }
        return Match(field: field, text: kept, ranges: ranges)
    }
}
