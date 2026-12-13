import Foundation

/// A speaker's confirmed name, cleaned as the Mac's `SpeakerName` is (`src/meeting/speakers.rs`): one
/// line, single spaces, nothing invisible, no markup characters, at most 64 characters, and never one of
/// Hushrelay's own labels (`You`, `Them`, `Speaker`, `Notes`, `Speaker <digits>`), so nobody can make their
/// words read as the person who recorded, or pass for an anonymous voice.
nonisolated enum HushrelayMeetingSpeakerName {
    static let maxCharacters = 64
    /// The characters that give Markdown and markup their structure: a name sits inside headings,
    /// subtitle tags and prompt lines.
    static let markup: Set<Character> = ["*", "`", "[", "]", "<", ">", "\\"]
    static let reserved = ["You", "Them", "Speaker", "Notes"]

    /// The name as it may be stored and shown, or nil when nothing usable is left or it is a reserved label.
    static func parse(_ shown: String) -> String? {
        var scalars = String.UnicodeScalarView()
        for scalar in shown.unicodeScalars {
            if scalar.properties.isWhitespace {
                scalars.append(" ")
            } else if !HushrelayWordsText.isHidden(scalar, inWrite: false), !isInvisible(scalar) {
                scalars.append(scalar)
            }
        }
        let visible = String(scalars).filter { !markup.contains($0) }
        let spaced = visible.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        let name = String(spaced.prefix(maxCharacters)).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !drawsNothing(name), !isReserved(name) else { return nil }
        return name
    }

    /// `You`, `Them`, `Speaker`, `Notes` in any case, or `Speaker` and digits.
    static func isReserved(_ name: String) -> Bool {
        if reserved.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return true }
        let parts = name.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].caseInsensitiveCompare("speaker") == .orderedSame else { return false }
        return !parts[1].isEmpty && parts[1].allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x061C, 0x200B, 0x200E, 0x200F, 0x202A...0x202E, 0x2060...0x2069, 0xFEFF, 0xE0000...0xE007F: true
        default: false
        }
    }

    /// Only spaces, joiners and variation selectors: a name like that draws nothing.
    private static func drawsNothing(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            scalar.properties.isWhitespace || isInvisible(scalar) || HushrelayWordsText.isHidden(scalar, inWrite: false)
                || scalar.value == 0x200C || scalar.value == 0x200D || (0xFE00...0xFE0F).contains(scalar.value)
        }
    }
}
