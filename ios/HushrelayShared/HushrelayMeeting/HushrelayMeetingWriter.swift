import Foundation

/// Writes a Hushrelay meeting file (`docs/specs/hushrelay-meeting.md`, "Writing"). It leaves out every entry a reader would skip,
/// by the reader's own rules in the reader's order, and says which and why, so it never writes a
/// file its own reader would skip anything in. It never writes audio, a path, the person's name for
/// the device or a link: the meeting has no place for any.
nonisolated enum HushrelayMeetingWriter {
    static let appName = "Hushrelay for iPhone"
    static let fallbackTitle = "Meeting"

    enum WriteError: Error, Equatable {
        /// An `id`, start or duration no reader could place; the app never passes one.
        case unplaceable
    }

    struct Output: Equatable, Sendable {
        var data: Data
        /// The meeting as written: what a reader returns for `data`.
        var meeting: HushrelayMeeting
        /// Paths in the app's own meeting (`segments[2]`, `summary.decisions[0]`) and why each was left out.
        var notExported: [HushrelayMeetingSkip]
    }

    static func write(_ meeting: HushrelayMeeting, appVersion: String) throws -> Output {
        let (clean, notExported) = try sanitized(meeting)
        return Output(
            data: Data(json(clean, appVersion: appVersion).utf8),
            meeting: clean,
            notExported: notExported
        )
    }

    /// `hushrelay-meeting-<yyyymmdd>-<hhmm>.hushrelaymeeting` from the UTC start, never the title.
    static func fileName(for start: HushrelayMeetingStart) -> String {
        let seconds = Int((Double(start.utcMs) / 1000).rounded(.down))
        let days = Int((Double(seconds) / 86_400).rounded(.down))
        let secondOfDay = seconds - days * 86_400
        // Civil-from-days (Howard Hinnant): the proleptic Gregorian date of a day count.
        let shifted = days + 719_468
        let era = shifted / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthPrime = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthPrime + 2) / 5 + 1
        let month = monthPrime < 10 ? monthPrime + 3 : monthPrime - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        return String(
            format: "hushrelay-meeting-%04d%02d%02d-%02d%02d.hushrelaymeeting",
            year, month, day, secondOfDay / 3_600, secondOfDay % 3_600 / 60
        )
    }

    /// The running app's version, `CFBundleShortVersionString`, for `madeBy.version`.
    static func appVersion(bundle: Bundle = .main) -> String {
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    /// Writes `data` to a private temporary folder, atomically (write, then rename).
    static func temporaryFile(_ data: Data, named name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("HushrelayMeetingExport-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    // MARK: Sanitizing

    /// The meeting with every entry a reader would skip taken out.
    static func sanitized(_ meeting: HushrelayMeeting) throws -> (HushrelayMeeting, [HushrelayMeetingSkip]) {
        typealias Limit = HushrelayMeetingReader.Limit
        guard HushrelayMeetingReader.isValidID(meeting.id),
              (0...Limit.startUtcMs).contains(meeting.start.utcMs),
              abs(meeting.start.offsetSeconds) <= Limit.offsetSeconds,
              (0...Limit.timeMs).contains(meeting.durationMs) else { throw WriteError.unplaceable }
        var skipped: [HushrelayMeetingSkip] = []
        func skip(_ path: String, _ reason: HushrelayMeetingSkipReason) {
            skipped.append(HushrelayMeetingSkip(path: path, reason: reason))
        }
        var out = HushrelayMeeting(id: meeting.id, start: meeting.start, durationMs: meeting.durationMs)

        if let zone = meeting.start.timeZone {
            let name = HushrelayWordsText.cleanLine(zone)
            if HushrelayMeetingReader.isValidTimeZone(name) { out.start.timeZone = name } else { skip("start.timeZone", .badField) }
        }
        let title = HushrelayWordsText.cleanLine(meeting.title ?? "")
        if HushrelayMeetingReader.titleProblem(title) == nil {
            out.title = title
        } else {
            out.title = fallbackTitle
            if meeting.title != nil { skip("title", .badField) }
        }
        out.device.kind = meeting.device.kind
        out.device.model = HushrelayMeetingReader.lineString(meeting.device.model, limit: Limit.short)
        out.device.os = HushrelayMeetingReader.lineString(meeting.device.os, limit: Limit.short)
        out.callApp = HushrelayMeetingReader.lineString(meeting.callApp, limit: Limit.short)
        out.cleanup = meeting.cleanup == .rules ? .rules : .none

        for (index, speaker) in meeting.speakers.enumerated() {
            let path = "speakers[\(index)]"
            guard out.speakers.count < Limit.speakers else { skip(path, .overLimit); continue }
            let name = HushrelayWordsText.cleanLine(speaker.name)
            guard HushrelayMeetingReader.isValidSpeakerID(speaker.id) else { skip(path, .badEntry); continue }
            if let problem = HushrelayMeetingReader.lineProblem(name, limit: Limit.speakerName) { skip(path, problem); continue }
            // Only a confirmed name, cleaned as the Mac's `SpeakerName`: Hushrelay's own labels (You, Speaker 2) are none.
            guard let confirmed = HushrelayMeetingSpeakerName.parse(name) else { skip(path, .badField); continue }
            guard !out.speakers.contains(where: { $0.id == speaker.id }) else { skip(path, .duplicate); continue }
            out.speakers.append(HushrelayMeetingSpeaker(id: speaker.id, name: confirmed))
        }
        out.segments = sanitizedSegments(meeting.segments, speakers: out.speakers, skipped: &skipped)

        out.summarizer = HushrelayMeetingSummarizer(
            engine: meeting.summarizer.engine == .unknown ? .none : meeting.summarizer.engine,
            model: HushrelayMeetingReader.lineString(meeting.summarizer.model, limit: Limit.model)
        )
        if out.summarizer.engine != .none, let summary = meeting.summary {
            out.summary = sanitizedSummary(summary, skipped: &skipped)
        }
        var lastStart = -1
        for (index, chapter) in meeting.chapters.enumerated() {
            let path = "chapters[\(index)]"
            guard out.chapters.count < Limit.chapters else { skip(path, .overLimit); continue }
            let title = HushrelayWordsText.cleanLine(chapter.title)
            if let problem = HushrelayMeetingReader.lineProblem(title, limit: Limit.chapterTitle) { skip(path, problem); continue }
            guard (0...Limit.timeMs).contains(chapter.startMs), chapter.startMs > lastStart else { skip(path, .badTiming); continue }
            let summary = HushrelayWordsText.cleanLine(chapter.summary)
            var kept = HushrelayMeetingChapter(title: title, startMs: chapter.startMs)
            if !HushrelayWordsText.hasHidden(summary), HushrelayWordsText.length(summary) <= Limit.chapterSummary {
                kept.summary = summary
            } else {
                skip(path + ".summary", .badField)
            }
            lastStart = chapter.startMs
            out.chapters.append(kept)
        }
        out.chaptersRefined = meeting.chaptersRefined && !out.chapters.isEmpty
        out.tags = HushrelayMeetingTags.normalize(meeting.tags)
        out.moments = sanitizedMoments(meeting.moments, meeting: out, skipped: &skipped)
        if let template = meeting.templateName {
            let name = HushrelayWordsText.cleanLine(template)
            if HushrelayMeetingReader.lineProblem(name, limit: Limit.templateName) == nil {
                out.templateName = name
            } else {
                skip("templateName", .badField)
            }
        }
        return (out, skipped)
    }

    /// Moments in time order (a bookmark's label shortened rather than lost), each by the reader's rules.
    private static func sanitizedMoments(
        _ moments: [HushrelayMeetingMoment], meeting: HushrelayMeeting, skipped: inout [HushrelayMeetingSkip]
    ) -> [HushrelayMeetingMoment] {
        typealias Limit = HushrelayMeetingReader.Limit
        let decided = Set((meeting.summary?.decisions ?? []).map(HushrelayMeetingReader.bodyKey))
        var kept: [HushrelayMeetingMoment] = []
        for (index, moment) in moments.enumerated().sorted(by: { $0.element.atMs < $1.element.atMs }) {
            let path = "moments[\(index)]"
            guard kept.count < Limit.moments else { skipped.append(HushrelayMeetingSkip(path: path, reason: .overLimit)); continue }
            guard (0...meeting.durationMs).contains(moment.atMs) else {
                skipped.append(HushrelayMeetingSkip(path: path, reason: .badTiming))
                continue
            }
            var text = moment.text.map(HushrelayWordsText.cleanLine)
            if moment.kind == .bookmark, let label = text {
                let short = String(String.UnicodeScalarView(label.unicodeScalars.prefix(Limit.momentText)))
                text = HushrelayMeetingReader.lineProblem(short, limit: Limit.momentText) == nil
                    ? HushrelayWordsText.cleanLine(short) : nil
            }
            if moment.kind == .decision, !decided.contains(HushrelayMeetingReader.bodyKey(text ?? "")) {
                skipped.append(HushrelayMeetingSkip(path: path, reason: .badEntry))
                continue
            }
            kept.append(HushrelayMeetingMoment(atMs: moment.atMs, kind: moment.kind, text: text))
        }
        return kept
    }

    private static func sanitizedSegments(
        _ segments: [HushrelayMeetingSegment],
        speakers: [HushrelayMeetingSpeaker],
        skipped: inout [HushrelayMeetingSkip]
    ) -> [HushrelayMeetingSegment] {
        struct Span: Hashable { var source: HushrelayMeetingSource; var start: Int; var end: Int }
        typealias Limit = HushrelayMeetingReader.Limit
        var kept: [HushrelayMeetingSegment] = []
        var spans: Set<Span> = []
        var total = 0
        for (index, segment) in segments.enumerated() {
            let path = "segments[\(index)]"
            func skip(_ reason: HushrelayMeetingSkipReason) { skipped.append(HushrelayMeetingSkip(path: path, reason: reason)) }
            guard kept.count < Limit.segments else { skip(.overLimit); continue }
            let text = HushrelayWordsText.cleanWrite(segment.text)
            let cleaned = HushrelayWordsText.cleanWrite(segment.cleaned)
            if let problem = HushrelayMeetingReader.segmentProblem(
                text: text, cleaned: cleaned, startMs: segment.startMs, endMs: segment.endMs
            ) {
                skip(problem)
                continue
            }
            let span = Span(source: segment.source, start: segment.startMs, end: segment.endMs)
            guard !spans.contains(span) else { skip(.duplicate); continue }
            let size = HushrelayWordsText.length(text) + HushrelayWordsText.length(cleaned)
            guard total + size <= Limit.totalText else { skip(.overLimit); continue }
            spans.insert(span)
            total += size
            var line = HushrelayMeetingSegment(
                startMs: segment.startMs, endMs: segment.endMs, source: segment.source, text: text, cleaned: cleaned
            )
            if let speaker = segment.speaker {
                if speakers.contains(where: { $0.id == speaker }) {
                    line.speaker = speaker
                } else {
                    skipped.append(HushrelayMeetingSkip(path: path + ".speaker", reason: .badField))
                }
            }
            kept.append(line)
        }
        return kept
    }

    private static func sanitizedSummary(
        _ summary: HushrelayMeetingSummary,
        skipped: inout [HushrelayMeetingSkip]
    ) -> HushrelayMeetingSummary? {
        typealias Limit = HushrelayMeetingReader.Limit
        func skip(_ path: String, _ reason: HushrelayMeetingSkipReason) {
            skipped.append(HushrelayMeetingSkip(path: path, reason: reason))
        }
        let text = HushrelayWordsText.cleanWrite(summary.text)
        if let problem = HushrelayMeetingReader.bodyProblem(text, limit: Limit.summaryText) {
            // A summary with no usable text is not a summary: the file carries none.
            skip("summary", problem)
            return nil
        }
        var out = HushrelayMeetingSummary(text: text)
        var keys: Set<String> = []
        for (index, decision) in summary.decisions.enumerated() {
            let path = "summary.decisions[\(index)]"
            guard out.decisions.count < Limit.items else { skip(path, .overLimit); continue }
            let cleaned = HushrelayWordsText.cleanWrite(decision)
            if let problem = HushrelayMeetingReader.bodyProblem(cleaned, limit: Limit.itemLength) { skip(path, problem); continue }
            guard keys.insert(HushrelayMeetingReader.bodyKey(cleaned)).inserted else { skip(path, .duplicate); continue }
            out.decisions.append(cleaned)
        }
        keys = []
        for (index, step) in summary.nextSteps.enumerated() {
            let path = "summary.nextSteps[\(index)]"
            guard out.nextSteps.count < Limit.items else { skip(path, .overLimit); continue }
            let cleaned = HushrelayWordsText.cleanWrite(step.text)
            if let problem = HushrelayMeetingReader.bodyProblem(cleaned, limit: Limit.itemLength) { skip(path, problem); continue }
            guard keys.insert(HushrelayMeetingReader.bodyKey(cleaned)).inserted else { skip(path, .duplicate); continue }
            var kept = HushrelayMeetingNextStep(text: cleaned)
            if let owner = step.owner {
                kept.owner = HushrelayMeetingReader.lineString(owner, limit: Limit.owner)
                if kept.owner == nil { skip(path + ".owner", .badField) }
            }
            out.nextSteps.append(kept)
        }
        if let generated = summary.generatedAtMs, (0...Limit.startUtcMs).contains(generated) { out.generatedAtMs = generated }
        out.excerpted = summary.excerpted
        return out
    }

    // MARK: JSON

    /// One object in the spec's order, UTF-8 without a byte order mark, non-ASCII as itself.
    private static func json(_ meeting: HushrelayMeeting, appVersion: String) -> String {
        var madeBy = "{\"app\": \(quote(appName))"
        let version = HushrelayWordsText.cleanLine(appVersion)
        if !version.isEmpty, !HushrelayWordsText.hasHidden(version),
           HushrelayWordsText.length(version) <= HushrelayMeetingReader.Limit.appVersion {
            madeBy += ", \"version\": \(quote(version))"
        }
        madeBy += "}"

        var start = "{\"utcMs\": \(meeting.start.utcMs), \"offsetSeconds\": \(meeting.start.offsetSeconds)"
        if let zone = meeting.start.timeZone { start += ", \"timeZone\": \(quote(zone))" }
        start += "}"

        var device: [String] = []
        if let kind = meeting.device.kind { device.append("\"kind\": \(quote(kind.rawValue))") }
        if let model = meeting.device.model { device.append("\"model\": \(quote(model))") }
        if let os = meeting.device.os { device.append("\"os\": \(quote(os))") }

        var fields = [
            "\"format\": \(quote(HushrelayMeetingReader.format))",
            "\"version\": \(meeting.tags.isEmpty && meeting.moments.isEmpty && meeting.templateName == nil ? 1 : 2)",
            "\"madeBy\": \(madeBy)",
            "\"id\": \(quote(meeting.id))",
            "\"title\": \(quote(meeting.title ?? fallbackTitle))",
            "\"start\": \(start)",
            "\"durationMs\": \(meeting.durationMs)",
            "\"device\": {\(device.joined(separator: ", "))}",
        ]
        if let callApp = meeting.callApp { fields.append("\"callApp\": \(quote(callApp))") }
        fields.append("\"cleanup\": {\"method\": \(quote(meeting.cleanup == .rules ? "rules" : "none"))}")
        if !meeting.speakers.isEmpty {
            let speakers = meeting.speakers.map { "    {\"id\": \(quote($0.id)), \"name\": \(quote($0.name))}" }
            fields.append("\"speakers\": \(list(speakers))")
        }
        fields.append("\"segments\": \(list(meeting.segments.map(segment)))")
        var summarizer = "{\"engine\": \(quote(meeting.summarizer.engine.rawValue))"
        if let model = meeting.summarizer.model { summarizer += ", \"model\": \(quote(model))" }
        fields.append("\"summarizer\": \(summarizer)}")
        if let summary = meeting.summary { fields.append("\"summary\": \(summaryJSON(summary))") }
        let chapters = meeting.chapters.map {
            "    {\"title\": \(quote($0.title)), \"summary\": \(quote($0.summary)), \"startMs\": \($0.startMs)}"
        }
        fields.append("\"chapters\": \(list(chapters))")
        if meeting.chaptersRefined { fields.append("\"chaptersRefined\": true") }
        if !meeting.tags.isEmpty { fields.append("\"tags\": [" + meeting.tags.map(quote).joined(separator: ", ") + "]") }
        if !meeting.moments.isEmpty {
            let moments = meeting.moments.map { moment in
                "    {\"atMs\": \(moment.atMs), \"kind\": \(quote(moment.kind.rawValue))"
                    + (moment.text.map { ", \"text\": \(quote($0))" } ?? "") + "}"
            }
            fields.append("\"moments\": \(list(moments))")
        }
        if let template = meeting.templateName { fields.append("\"templateName\": \(quote(template))") }
        return "{\n  " + fields.joined(separator: ",\n  ") + "\n}\n"
    }

    private static func segment(_ segment: HushrelayMeetingSegment) -> String {
        var line = "    {\"startMs\": \(segment.startMs), \"endMs\": \(segment.endMs), \"source\": \(quote(segment.source.rawValue))"
        line += ", \"text\": \(quote(segment.text)), \"cleaned\": \(quote(segment.cleaned))"
        if let speaker = segment.speaker { line += ", \"speaker\": \(quote(speaker))" }
        return line + "}"
    }

    private static func summaryJSON(_ summary: HushrelayMeetingSummary) -> String {
        var fields = ["\"text\": \(quote(summary.text))"]
        fields.append("\"decisions\": [" + summary.decisions.map(quote).joined(separator: ", ") + "]")
        let steps = summary.nextSteps.map { step in
            "{\"text\": \(quote(step.text))" + (step.owner.map { ", \"owner\": \(quote($0))" } ?? "") + "}"
        }
        fields.append("\"nextSteps\": [" + steps.joined(separator: ", ") + "]")
        if let generated = summary.generatedAtMs { fields.append("\"generatedAtMs\": \(generated)") }
        if let excerpted = summary.excerpted { fields.append("\"excerpted\": \(excerpted)") }
        return "{" + fields.joined(separator: ", ") + "}"
    }

    private static func list(_ items: [String]) -> String {
        items.isEmpty ? "[]" : "[\n" + items.joined(separator: ",\n") + "\n  ]"
    }

    static func quote(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }
}
