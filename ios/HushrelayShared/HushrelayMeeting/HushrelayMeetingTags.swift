import Foundation

/// The person's own labels on a meeting, by the desktop's rules (`src/meeting/tags.rs`, Labs › Meeting tags),
/// held to `tests/fixtures/hushrelay-meeting/tags.json`. A kept tag is also one a meeting file reader keeps.
nonisolated enum HushrelayMeetingTags {
    static let limit = HushrelayMeetingReader.Limit.tags
    static let maxCharacters = HushrelayMeetingReader.Limit.tag

    /// One tag as Hushrelay keeps it: control characters as spaces, hidden characters out, whitespace runs as
    /// one space, cut at 64 Unicode scalars and trimmed. nil when nothing is left.
    static func normalize(_ raw: String) -> String? {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            if scalar.properties.generalCategory == .control {
                scalars.append(" ")
            } else if !HushrelayWordsText.isHidden(scalar, inWrite: false) {
                scalars.append(scalar)
            }
        }
        var cut = Array(HushrelayWordsText.cleanLine(String(scalars)).unicodeScalars.prefix(maxCharacters))
        while let last = cut.last, HushrelayWordsText.isWhitespace(last) { cut.removeLast() }
        var tag = String.UnicodeScalarView()
        tag.append(contentsOf: cut)
        return tag.isEmpty ? nil : String(tag)
    }

    /// Normalized tags in their order, each once regardless of case (the first spelling wins), at most 20.
    static func normalize(_ tags: [String]) -> [String] {
        var kept: [String] = []
        var keys: Set<String> = []
        for tag in tags.compactMap(normalize) where kept.count < limit {
            if keys.insert(HushrelayMeetingReader.bodyKey(tag)).inserted { kept.append(tag) }
        }
        return kept
    }

    /// Every tag on these meetings, once each, in the order first seen: what the list filters by.
    static func all(in meetings: [HushrelayMeeting]) -> [String] {
        var seen: Set<String> = []
        return meetings.flatMap(\.tags).filter { seen.insert(HushrelayMeetingReader.bodyKey($0)).inserted }
    }

    /// The tag a list is filtered by: `selected` while a meeting still has it, else none.
    static func filter(_ selected: String?, in meetings: [HushrelayMeeting]) -> String? {
        selected.flatMap { tag in meetings.contains { has($0, tag: tag) } ? tag : nil }
    }

    static func has(_ meeting: HushrelayMeeting, tag: String) -> Bool {
        let key = HushrelayMeetingReader.bodyKey(tag)
        return meeting.tags.contains { HushrelayMeetingReader.bodyKey($0) == key }
    }
}
