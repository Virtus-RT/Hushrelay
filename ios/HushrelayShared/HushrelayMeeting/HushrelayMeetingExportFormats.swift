import Foundation

/// A meeting as Markdown, plain text, text with timestamps or speakers, SRT and WebVTT
/// (`docs/specs/hushrelay-meeting.md`, "Export as text and subtitles"): the desktop's
/// `src/meeting/export_formats.rs`, byte for byte, held to `tests/fixtures/hushrelay-meeting/export/`.
nonisolated enum HushrelayMeetingExportFormat: String, CaseIterable, Identifiable, Sendable {
    case markdown, text, textTimestamps, textSpeakers, srt, vtt

    var id: String { rawValue }

    var suffix: String {
        switch self {
        case .markdown: ".md"
        case .text: ".txt"
        case .textTimestamps: "-timestamps.txt"
        case .textSpeakers: "-speakers.txt"
        case .srt: ".srt"
        case .vtt: ".vtt"
        }
    }
}

/// What every format is rendered from: the meeting, and each line's label and chosen text.
nonisolated struct HushrelayMeetingExport: Sendable {
    enum TextChoice: Sendable { case raw, cleaned }

    struct Line: Equatable, Sendable {
        var startMs: Int
        var endMs: Int
        var label: String?
        var text: String
    }

    var meeting: HushrelayMeeting
    var lines: [Line]

    /// Each line labelled by its speaker's name, else `You` or `Them` by its track, unless `labels` (by
    /// speaker id) names it otherwise; a `room` line has no label.
    init(_ meeting: HushrelayMeeting, text: TextChoice, labels: [String: String] = [:]) {
        self.meeting = meeting
        let names = Dictionary(meeting.speakers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        lines = meeting.segments.map { segment in
            let label = segment.speaker.flatMap { labels[$0] ?? names[$0] } ?? {
                switch segment.source {
                case .microphone: "You"
                case .system: "Them"
                case .room: nil
                }
            }()
            return Line(
                startMs: segment.startMs, endMs: segment.endMs, label: label,
                text: text == .raw ? segment.text : segment.cleaned
            )
        }
    }

    var hasLabels: Bool { lines.contains { $0.label != nil } }

    func render(_ format: HushrelayMeetingExportFormat) -> String {
        switch format {
        case .markdown: markdown()
        case .text: text { _ in "" }
        case .textTimestamps: text { "[\(Self.clock($0.startMs))] " }
        case .textSpeakers: text { $0.label.map { "\($0): " } ?? "" }
        case .srt, .vtt: subtitles(format)
        }
    }

    /// `hushrelay-meeting-<yyyymmdd>-<hhmm>` from the UTC start, never the title, with the format's suffix.
    func fileName(_ format: HushrelayMeetingExportFormat) -> String {
        let name = HushrelayMeetingWriter.fileName(for: HushrelayMeetingStart(utcMs: meeting.start.utcMs, offsetSeconds: 0))
        return String(name.dropLast(".hushrelaymeeting".count)) + format.suffix
    }

    private func text(_ prefix: (Line) -> String) -> String {
        var out = ""
        for line in lines {
            let text = Self.oneLine(line.text)
            if !text.isEmpty { out += prefix(line) + text + "\n" }
        }
        return out
    }

    private func subtitles(_ format: HushrelayMeetingExportFormat) -> String {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;", options: .literal)
                .replacingOccurrences(of: "<", with: "&lt;", options: .literal)
                .replacingOccurrences(of: ">", with: "&gt;", options: .literal)
        }
        var out = format == .vtt ? "WEBVTT\n\n" : ""
        var number = 0
        for line in lines {
            let text = Self.cueText(line.text)
            if text.isEmpty { continue }
            number += 1
            let start = line.startMs
            let end = max(line.endMs, start)
            if format == .srt {
                let label = line.label.map { "\($0): " } ?? ""
                out += "\(number)\n\(Self.subtitleTime(start, ",")) --> \(Self.subtitleTime(end, ","))\n\(label)\(text)\n\n"
            } else {
                let voice = line.label.map { "<v \(escaped($0))>" } ?? ""
                out += "\(Self.subtitleTime(start, ".")) --> \(Self.subtitleTime(end, "."))\n\(voice)\(escaped(text))\n\n"
            }
        }
        return out
    }

    private func markdown() -> String {
        let local = Self.recorderClock(utcMs: meeting.start.utcMs, offsetSeconds: meeting.start.offsetSeconds)
        let date = String(local.prefix(10))
        let time = String(local.dropFirst(11).prefix(5))
        let offset = String(local.dropFirst(19))
        let title = meeting.title ?? "Meeting \(date) \(time)"
        let duration = Self.clock(meeting.durationMs)
        var front = "---\ntitle: \(Self.yaml(title))\ndate: \(Self.yaml(local))\nduration: \(Self.yaml(duration))\n"
        if let template = meeting.templateName { front += "template: \(Self.yaml(template))\n" }
        if !meeting.tags.isEmpty {
            front += "tags:\n" + meeting.tags.map { "  - \(Self.yaml($0))\n" }.joined()
        }
        front += "---"
        var header = "- Started: \(date) \(time) (UTC\(offset))\n- Duration: \(duration)"
        if let app = meeting.callApp { header += "\n- App: \(app)" }
        var blocks = [front, "# \(title)", header]
        if let summary = meeting.summary {
            blocks.append("## Summary")
            let text = Self.trimmed(summary.text)
            if !text.isEmpty { blocks.append(text) }
            let steps = summary.nextSteps.map { step in
                Self.oneLine(step.text) + (step.owner.map { " (\($0))" } ?? "")
            }
            for (heading, items) in [("## Decisions", summary.decisions.map(Self.oneLine)), ("## Next steps", steps)]
            where !items.isEmpty {
                blocks.append(heading)
                blocks.append(Self.bullets(items))
            }
            blocks.append("Written by \(Self.shown(meeting.summarizer.engine)) on the recording device; may be wrong.")
        }
        let bookmarks = meeting.moments.filter { $0.kind == .bookmark }
        if !bookmarks.isEmpty {
            blocks.append("## Bookmarks")
            blocks.append(Self.bullets(bookmarks.map { moment in
                Self.clock(moment.atMs) + (moment.text.map { " · \($0)" } ?? "")
            }))
        }
        if !meeting.chapters.isEmpty {
            blocks.append("## Chapters")
            blocks.append(meeting.chapters.enumerated().map { index, chapter in
                "\(index + 1). \(Self.clock(chapter.startMs)) · \(chapter.title)"
                    + (chapter.summary.isEmpty ? "" : " — \(chapter.summary)")
            }.joined(separator: "\n"))
        }
        blocks.append("## Transcript")
        let before = blocks.count
        for line in lines {
            let text = Self.oneLine(line.text)
            if text.isEmpty { continue }
            let clock = Self.clock(line.startMs)
            blocks.append(line.label.map { "**\($0)** · \(clock)\n\(text)" } ?? "**\(clock)**\n\(text)")
        }
        if blocks.count == before { blocks.append("_No speech was transcribed._") }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    // MARK: Pieces, the same on every platform

    static func shown(_ engine: HushrelayMeetingEngine) -> String {
        switch engine {
        case .appleFoundationModels: "Apple Foundation Models"
        case .geminiNano: "Gemini Nano"
        case .opencode: "OpenCode"
        case .none: "nothing"
        case .unknown: "an unknown summarizer"
        }
    }

    private static func bullets(_ items: [String]) -> String {
        items.map { "- \($0)" }.joined(separator: "\n")
    }

    /// YAML double-quoted, with `\` and `"` escaped.
    private static func yaml(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\", options: .literal)
            .replacingOccurrences(of: "\"", with: "\\\"", options: .literal) + "\""
    }

    /// Every run of White_Space as one space, ends trimmed.
    static func oneLine(_ text: String) -> String {
        text.unicodeScalars.split(whereSeparator: HushrelayWordsText.isWhitespace)
            .map { String(String.UnicodeScalarView($0)) }
            .joined(separator: " ")
    }

    /// White_Space off both ends; nothing inside changes.
    static func trimmed(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        guard let first = scalars.firstIndex(where: { !HushrelayWordsText.isWhitespace($0) }),
              let last = scalars.lastIndex(where: { !HushrelayWordsText.isWhitespace($0) }) else { return "" }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: scalars[first...last])
        return String(out)
    }

    /// The line's own lines, trimmed, blank ones dropped, and no `-->` left to end or break a cue.
    static func cueText(_ text: String) -> String {
        var text = text
        while text.range(of: "-->", options: .literal) != nil {
            text = text.replacingOccurrences(of: "-->", with: "->", options: .literal)
        }
        return text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
            .map { trimmed(String(String.UnicodeScalarView($0))) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Whole seconds as `MM:SS`, minutes growing past 59.
    static func clock(_ ms: Int) -> String {
        let seconds = ms / 1000
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    /// `HH:MM:SS,mmm` (SRT) or `HH:MM:SS.mmm` (VTT); hours grow past 99.
    static func subtitleTime(_ ms: Int, _ separator: String) -> String {
        String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, separator, ms % 1000)
    }

    /// The instant on the recorder's own clock, RFC 3339: `2026-09-21T15:21:40+01:00`.
    static func recorderClock(utcMs: Int, offsetSeconds: Int) -> String {
        let seconds = Int((Double(utcMs) / 1000).rounded(.down)) + offsetSeconds
        let days = Int((Double(seconds) / 86_400).rounded(.down))
        let ofDay = seconds - days * 86_400
        let shifted = days + 719_468
        let era = Int((Double(shifted) / 146_097).rounded(.down))
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthPrime = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthPrime + 2) / 5 + 1
        let month = monthPrime < 10 ? monthPrime + 3 : monthPrime - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        let offset = abs(offsetSeconds)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d%@%02d:%02d",
            year, month, day, ofDay / 3_600, ofDay % 3_600 / 60, ofDay % 60,
            offsetSeconds < 0 ? "-" : "+", offset / 3_600, offset % 3_600 / 60
        )
    }
}
