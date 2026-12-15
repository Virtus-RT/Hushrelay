import CoreFoundation
import Foundation

/// Reads a Hushrelay meeting file (`.hushrelaymeeting`) exactly as `docs/specs/hushrelay-meeting.md` says: refuse a
/// file that isn't one, otherwise read what it can and skip each entry that breaks a rule. The check
/// pass and the text rules are the words file's (`HushrelayWordsCheck`, `HushrelayWordsText`): the spec
/// makes them the same on every platform.
nonisolated enum HushrelayMeetingReader {
    static let version = 2
    static let format = "hushrelay.meeting"
    static let maxBytes = 16 * 1024 * 1024

    enum Limit {
        static let timeMs = 172_800_000
        static let startUtcMs = 4_102_444_800_000
        static let offsetSeconds = 64_800
        static let idLength = 64
        static let segments = 10_000
        static let segmentText = 4_000
        static let totalText = 2_000_000
        static let speakers = 64
        static let speakerName = 64
        static let items = 50
        static let itemLength = 500
        static let owner = 64
        static let summaryText = 4_000
        static let chapters = 200
        static let chapterTitle = 120
        static let chapterSummary = 500
        static let title = 200
        static let short = 64
        static let appVersion = 32
        static let model = 128
        static let timeZone = 64
        static let tags = 20
        static let tag = 64
        static let moments = 200
        static let momentText = 120
        static let templateName = 64
    }

    /// Reads at most 16 MiB + 1 byte, refusing anything larger before reading it; nil when the file
    /// can't be opened or read at all.
    static func read(contentsOf url: URL) -> HushrelayMeetingReadResult? {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxBytes {
            return .refused(.tooLarge)
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes + 1) else { return read(Data()) }
        return read(data)
    }

    static func read(_ data: Data) -> HushrelayMeetingReadResult {
        guard data.count <= maxBytes else { return .refused(.tooLarge) }
        var bytes = [UInt8](data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        // Swift's decoder repairs any bad byte, overlong form or encoded surrogate, so the bytes
        // come back unchanged only when they were valid UTF-8.
        guard Array(String(decoding: bytes, as: UTF8.self).utf8) == bytes else { return .refused(.notUTF8) }
        guard bytes.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }) else {
            return .refused(.empty)
        }
        if let refusal = HushrelayWordsCheck.check(bytes) {
            return .refused(HushrelayMeetingRefusal(rawValue: refusal.rawValue) ?? .notJSON)
        }
        guard let root = try? JSONSerialization.jsonObject(with: Data(bytes), options: [.fragmentsAllowed]) else {
            return .refused(.notJSON)
        }
        // NSDictionary, never [String: Any]: two keys that differ only in normalization are two
        // keys here, and bridging them into one Swift dictionary would trap.
        guard let object = root as? NSDictionary else { return .refused(.notAnObject) }
        guard let format = object.value(for: "format") as? String, format.utf8.elementsEqual(Self.format.utf8) else {
            return .refused(.notHushrelayMeeting)
        }
        guard let version = wholeNumber(object.value(for: "version")), version >= 1 else {
            return .refused(.badVersion)
        }
        guard let identity = readIdentity(object) else { return .refused(.badMeeting) }

        var skipped: [HushrelayMeetingSkip] = []
        var file = HushrelayMeetingFile(
            version: version,
            meeting: HushrelayMeeting(id: identity.id, start: identity.start, durationMs: identity.durationMs)
        )
        let known: Set<String> = [
            "format", "version", "madeBy", "id", "title", "start", "durationMs", "device", "callApp", "cleanup",
            "speakers", "segments", "summarizer", "summary", "chapters", "chaptersRefined", "tags", "moments",
            "templateName",
        ]
        for key in object.stringKeys where !known.contains(key) {
            skipped.append(HushrelayMeetingSkip(path: key, reason: .unknownField))
        }
        skipped += identity.skipped
        if let value = object.value(for: "madeBy") { file.madeBy = readMadeBy(value, skipped: &skipped) }
        if let value = object.value(for: "title") {
            if let title = lineString(value, limit: Limit.title), titleProblem(title) == nil {
                file.meeting.title = title
            } else {
                skipped.append(HushrelayMeetingSkip(path: "title", reason: .badField))
            }
        }
        if let value = object.value(for: "callApp") {
            if let app = lineString(value, limit: Limit.short) {
                file.meeting.callApp = app
            } else {
                skipped.append(HushrelayMeetingSkip(path: "callApp", reason: .badField))
            }
        }
        if let value = object.value(for: "device") { file.meeting.device = readDevice(value, skipped: &skipped) }
        if let value = object.value(for: "cleanup") { file.meeting.cleanup = readCleanup(value, skipped: &skipped) }
        if let value = object.value(for: "speakers") {
            if let entries = value as? NSArray {
                file.meeting.speakers = readSpeakers(entries, skipped: &skipped)
            } else {
                skipped.append(HushrelayMeetingSkip(path: "speakers", reason: .badPart))
            }
        }
        if let value = object.value(for: "segments") {
            if let entries = value as? NSArray {
                file.meeting.segments = readSegments(entries, speakers: file.meeting.speakers, skipped: &skipped)
            } else {
                skipped.append(HushrelayMeetingSkip(path: "segments", reason: .badPart))
            }
        }
        if let value = object.value(for: "summary") {
            if let summary = value as? NSDictionary {
                file.meeting.summary = readSummary(summary, skipped: &skipped)
            } else {
                skipped.append(HushrelayMeetingSkip(path: "summary", reason: .badPart))
            }
        }
        file.meeting.summarizer = readSummarizer(
            object.value(for: "summarizer"), hasSummary: file.meeting.summary != nil, skipped: &skipped
        )
        if let value = object.value(for: "chapters") {
            if let entries = value as? NSArray {
                file.meeting.chapters = readChapters(entries, skipped: &skipped)
            } else {
                skipped.append(HushrelayMeetingSkip(path: "chapters", reason: .badPart))
            }
        }
        if let value = object.value(for: "chaptersRefined") {
            if let flag = boolean(value) {
                file.meeting.chaptersRefined = flag
            } else {
                skipped.append(HushrelayMeetingSkip(path: "chaptersRefined", reason: .badField))
            }
        }
        if let value = object.value(for: "tags") {
            if let entries = value as? NSArray {
                file.meeting.tags = readTags(entries, skipped: &skipped)
            } else {
                skipped.append(HushrelayMeetingSkip(path: "tags", reason: .badPart))
            }
        }
        if let value = object.value(for: "moments") {
            if let entries = value as? NSArray {
                file.meeting.moments = readMoments(
                    entries, durationMs: file.meeting.durationMs,
                    decisions: file.meeting.summary?.decisions ?? [], skipped: &skipped
                )
            } else {
                skipped.append(HushrelayMeetingSkip(path: "moments", reason: .badPart))
            }
        }
        if let value = object.value(for: "templateName") {
            if let raw = value as? String, case let name = HushrelayWordsText.cleanLine(raw),
               lineProblem(name, limit: Limit.templateName) == nil {
                file.meeting.templateName = name
            } else {
                skipped.append(HushrelayMeetingSkip(path: "templateName", reason: .badField))
            }
        }
        file.skipped = skipped
        return .read(file)
    }

    // MARK: Rules shared with the writer

    /// An `id`: 1 to 64 ASCII letters and digits first, then letters, digits, `.`, `_` or `-`.
    static func isValidID(_ id: String) -> Bool {
        let scalars = Array(id.unicodeScalars)
        guard (1...Limit.idLength).contains(scalars.count) else { return false }
        func alphanumeric(_ scalar: Unicode.Scalar) -> Bool {
            (scalar >= "a" && scalar <= "z") || (scalar >= "A" && scalar <= "Z") || (scalar >= "0" && scalar <= "9")
        }
        guard alphanumeric(scalars[0]) else { return false }
        return scalars.dropFirst().allSatisfy { alphanumeric($0) || $0 == "." || $0 == "_" || $0 == "-" }
    }

    /// An IANA name's shape: 1 to 64 ASCII letters, digits and `_ + - /`.
    static func isValidTimeZone(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        guard (1...Limit.timeZone).contains(scalars.count) else { return false }
        return scalars.allSatisfy {
            ($0 >= "a" && $0 <= "z") || ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9") || "_+-/".unicodeScalars.contains($0)
        }
    }

    static func isValidSpeakerID(_ id: String) -> Bool {
        guard id.hasPrefix("s") else { return false }
        let digits = Array(id.dropFirst().unicodeScalars)
        guard (1...6).contains(digits.count), digits.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return false }
        return digits[0] != "0"
    }

    /// The first rule a body string (cleaned as a write) breaks: hidden characters, no letter or
    /// digit, over `limit` characters.
    static func bodyProblem(_ text: String, limit: Int) -> HushrelayMeetingSkipReason? {
        if HushrelayWordsText.hasHidden(text, inWrite: true) { return .hiddenCharacters }
        if !HushrelayWordsText.hasLetterOrDigit(text) { return .noLetters }
        if HushrelayWordsText.length(text) > limit { return .tooLong }
        return nil
    }

    /// The first rule a line string (cleaned as a line) breaks.
    static func lineProblem(_ text: String, limit: Int) -> HushrelayMeetingSkipReason? {
        if HushrelayWordsText.hasHidden(text) { return .hiddenCharacters }
        if !HushrelayWordsText.hasLetterOrDigit(text) { return .noLetters }
        if HushrelayWordsText.length(text) > limit { return .tooLong }
        return nil
    }

    static func titleProblem(_ title: String) -> HushrelayMeetingSkipReason? {
        lineProblem(title, limit: Limit.title)
    }

    /// Rules 4 to 7 of segments, in the spec's order, for a segment of the right shape.
    static func segmentProblem(text: String, cleaned: String?, startMs: Int, endMs: Int) -> HushrelayMeetingSkipReason? {
        if HushrelayWordsText.hasHidden(text, inWrite: true) || (cleaned.map { HushrelayWordsText.hasHidden($0, inWrite: true) } ?? false) {
            return .hiddenCharacters
        }
        if !HushrelayWordsText.hasLetterOrDigit(text) { return .noLetters }
        if HushrelayWordsText.length(text) > Limit.segmentText
            || (cleaned.map { HushrelayWordsText.length($0) > Limit.segmentText } ?? false) {
            return .tooLong
        }
        if endMs < startMs || startMs < 0 || endMs > Limit.timeMs || startMs > Limit.timeMs { return .badTiming }
        return nil
    }

    /// The comparison key of a body string: its cleaned text, fully lowercased, final sigma as σ.
    static func bodyKey(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            for lower in scalar.properties.lowercaseMapping.unicodeScalars {
                scalars.append(lower == "\u{03C2}" ? "\u{03C3}" : lower)
            }
        }
        return String(scalars)
    }

    /// A field-shaped line string: empty, too long or hidden characters make it unusable.
    static func lineString(_ value: Any?, limit: Int) -> String? {
        guard let raw = value as? String else { return nil }
        let text = HushrelayWordsText.cleanLine(raw)
        guard !text.isEmpty, !HushrelayWordsText.hasHidden(text), HushrelayWordsText.length(text) <= limit else { return nil }
        return text
    }

    // MARK: Parts

    private struct Identity {
        var id: String
        var start: HushrelayMeetingStart
        var durationMs: Int
        var skipped: [HushrelayMeetingSkip]
    }

    private static func readIdentity(_ object: NSDictionary) -> Identity? {
        guard let id = object.value(for: "id") as? String, isValidID(id),
              let start = object.value(for: "start") as? NSDictionary,
              let utcMs = wholeNumber(start.value(for: "utcMs")), (0...Limit.startUtcMs).contains(utcMs),
              let offset = wholeNumber(start.value(for: "offsetSeconds")), abs(offset) <= Limit.offsetSeconds,
              let duration = wholeNumber(object.value(for: "durationMs")), (0...Limit.timeMs).contains(duration)
        else { return nil }
        var skipped: [HushrelayMeetingSkip] = []
        var result = HushrelayMeetingStart(utcMs: utcMs, offsetSeconds: offset)
        for key in start.stringKeys where !["utcMs", "offsetSeconds", "timeZone"].contains(key) {
            skipped.append(HushrelayMeetingSkip(path: "start." + key, reason: .unknownField))
        }
        if let value = start.value(for: "timeZone") {
            if let raw = value as? String, isValidTimeZone(HushrelayWordsText.cleanLine(raw)) {
                result.timeZone = HushrelayWordsText.cleanLine(raw)
            } else {
                skipped.append(HushrelayMeetingSkip(path: "start.timeZone", reason: .badField))
            }
        }
        return Identity(id: id, start: result, durationMs: duration, skipped: skipped)
    }

    private static func readMadeBy(_ value: Any, skipped: inout [HushrelayMeetingSkip]) -> HushrelayMeetingMadeBy {
        var madeBy = HushrelayMeetingMadeBy()
        guard let object = value as? NSDictionary else {
            skipped.append(HushrelayMeetingSkip(path: "madeBy", reason: .badField))
            return madeBy
        }
        for key in object.stringKeys {
            let limit: Int
            switch key {
            case "app": limit = Limit.short
            case "version": limit = Limit.appVersion
            default:
                skipped.append(HushrelayMeetingSkip(path: "madeBy." + key, reason: .unknownField))
                continue
            }
            guard let text = lineString(object.value(for: key), limit: limit) else {
                skipped.append(HushrelayMeetingSkip(path: "madeBy." + key, reason: .badField))
                continue
            }
            if key == "app" { madeBy.app = text } else { madeBy.version = text }
        }
        return madeBy
    }

    private static func readDevice(_ value: Any, skipped: inout [HushrelayMeetingSkip]) -> HushrelayMeetingDevice {
        var device = HushrelayMeetingDevice()
        guard let object = value as? NSDictionary else {
            skipped.append(HushrelayMeetingSkip(path: "device", reason: .badField))
            return device
        }
        for key in object.stringKeys {
            switch key {
            case "kind":
                if let raw = object.value(for: key) as? String, let kind = HushrelayMeetingDevice.Kind(rawValue: raw) {
                    device.kind = kind
                } else {
                    skipped.append(HushrelayMeetingSkip(path: "device.kind", reason: .badField))
                }
            case "model", "os":
                if let text = lineString(object.value(for: key), limit: Limit.short) {
                    if key == "model" { device.model = text } else { device.os = text }
                } else {
                    skipped.append(HushrelayMeetingSkip(path: "device." + key, reason: .badField))
                }
            default:
                skipped.append(HushrelayMeetingSkip(path: "device." + key, reason: .unknownField))
            }
        }
        return device
    }

    private static func readCleanup(_ value: Any, skipped: inout [HushrelayMeetingSkip]) -> HushrelayMeetingCleanup {
        guard let object = value as? NSDictionary else {
            skipped.append(HushrelayMeetingSkip(path: "cleanup", reason: .badField))
            return .unknown
        }
        for key in object.stringKeys where key != "method" {
            skipped.append(HushrelayMeetingSkip(path: "cleanup." + key, reason: .unknownField))
        }
        guard let raw = object.value(for: "method") as? String, raw == "rules" || raw == "none" else {
            skipped.append(HushrelayMeetingSkip(path: "cleanup.method", reason: .badField))
            return .unknown
        }
        return HushrelayMeetingCleanup(rawValue: raw) ?? .unknown
    }

    private static func readSpeakers(_ entries: NSArray, skipped: inout [HushrelayMeetingSkip]) -> [HushrelayMeetingSpeaker] {
        var speakers: [HushrelayMeetingSpeaker] = []
        for (index, value) in entries.enumerated() {
            let path = "speakers[\(index)]"
            func skip(_ reason: HushrelayMeetingSkipReason) { skipped.append(HushrelayMeetingSkip(path: path, reason: reason)) }
            guard speakers.count < Limit.speakers else { skip(.overLimit); continue }
            guard let entry = value as? NSDictionary,
                  let id = entry.value(for: "id") as? String, isValidSpeakerID(id),
                  let rawName = entry.value(for: "name") as? String else {
                skip(.badEntry)
                continue
            }
            let name = HushrelayWordsText.cleanLine(rawName)
            if let problem = lineProblem(name, limit: Limit.speakerName) { skip(problem); continue }
            guard !speakers.contains(where: { $0.id == id }) else { skip(.duplicate); continue }
            for field in entry.stringKeys where field != "id" && field != "name" {
                skipped.append(HushrelayMeetingSkip(path: path + "." + field, reason: .unknownField))
            }
            speakers.append(HushrelayMeetingSpeaker(id: id, name: name))
        }
        return speakers
    }

    private static func readSegments(
        _ entries: NSArray,
        speakers: [HushrelayMeetingSpeaker],
        skipped: inout [HushrelayMeetingSkip]
    ) -> [HushrelayMeetingSegment] {
        struct Span: Hashable { var source: HushrelayMeetingSource; var start: Int; var end: Int }
        var segments: [HushrelayMeetingSegment] = []
        var spans: Set<Span> = []
        var total = 0
        for (index, value) in entries.enumerated() {
            let path = "segments[\(index)]"
            func skip(_ reason: HushrelayMeetingSkipReason) { skipped.append(HushrelayMeetingSkip(path: path, reason: reason)) }
            guard segments.count < Limit.segments else { skip(.overLimit); continue }
            guard let entry = value as? NSDictionary,
                  let startMs = wholeNumber(entry.value(for: "startMs")),
                  let endMs = wholeNumber(entry.value(for: "endMs")),
                  let rawSource = entry.value(for: "source") as? String,
                  let rawText = entry.value(for: "text") as? String else {
                skip(.badEntry)
                continue
            }
            guard let source = HushrelayMeetingSource(rawValue: rawSource) else { skip(.badEntry); continue }
            let text = HushrelayWordsText.cleanWrite(rawText)
            let rawCleaned = entry.value(for: "cleaned") as? String
            let cleaned = rawCleaned.map(HushrelayWordsText.cleanWrite)
            if let problem = segmentProblem(text: text, cleaned: cleaned, startMs: startMs, endMs: endMs) {
                skip(problem)
                continue
            }
            let span = Span(source: source, start: startMs, end: endMs)
            guard !spans.contains(span) else { skip(.duplicate); continue }
            let size = HushrelayWordsText.length(text) + HushrelayWordsText.length(cleaned ?? text)
            guard total + size <= Limit.totalText else { skip(.overLimit); continue }

            spans.insert(span)
            total += size
            var segment = HushrelayMeetingSegment(
                startMs: startMs, endMs: endMs, source: source, text: text, cleaned: cleaned ?? text
            )
            for field in entry.stringKeys {
                switch field {
                case "startMs", "endMs", "source", "text", "cleaned":
                    break
                case "speaker":
                    if let id = entry.value(for: field) as? String, speakers.contains(where: { $0.id == id }) {
                        segment.speaker = id
                    } else {
                        skipped.append(HushrelayMeetingSkip(path: path + ".speaker", reason: .badField))
                    }
                default:
                    skipped.append(HushrelayMeetingSkip(path: path + "." + field, reason: .unknownField))
                }
            }
            if cleaned == nil { skipped.append(HushrelayMeetingSkip(path: path + ".cleaned", reason: .badField)) }
            segments.append(segment)
        }
        return segments
    }

    private static func readSummary(_ object: NSDictionary, skipped: inout [HushrelayMeetingSkip]) -> HushrelayMeetingSummary {
        var summary = HushrelayMeetingSummary()
        for key in object.stringKeys {
            let path = "summary." + key
            switch key {
            case "text": break
            case "decisions":
                if let entries = object.value(for: key) as? NSArray {
                    summary.decisions = readDecisions(entries, skipped: &skipped)
                } else {
                    skipped.append(HushrelayMeetingSkip(path: path, reason: .badPart))
                }
            case "nextSteps":
                if let entries = object.value(for: key) as? NSArray {
                    summary.nextSteps = readNextSteps(entries, skipped: &skipped)
                } else {
                    skipped.append(HushrelayMeetingSkip(path: path, reason: .badPart))
                }
            case "generatedAtMs":
                if let ms = wholeNumber(object.value(for: key)), ms >= 0 {
                    summary.generatedAtMs = ms
                } else {
                    skipped.append(HushrelayMeetingSkip(path: path, reason: .badField))
                }
            case "excerpted":
                if let flag = boolean(object.value(for: key)) {
                    summary.excerpted = flag
                } else {
                    skipped.append(HushrelayMeetingSkip(path: path, reason: .badField))
                }
            default:
                skipped.append(HushrelayMeetingSkip(path: path, reason: .unknownField))
            }
        }
        if let raw = object.value(for: "text") as? String {
            let text = HushrelayWordsText.cleanWrite(raw)
            if bodyProblem(text, limit: Limit.summaryText) == nil {
                summary.text = text
            } else {
                skipped.append(HushrelayMeetingSkip(path: "summary.text", reason: .badField))
            }
        } else {
            skipped.append(HushrelayMeetingSkip(path: "summary.text", reason: .badField))
        }
        return summary
    }

    private static func readDecisions(_ entries: NSArray, skipped: inout [HushrelayMeetingSkip]) -> [String] {
        var decisions: [String] = []
        var keys: Set<String> = []
        for (index, value) in entries.enumerated() {
            let path = "summary.decisions[\(index)]"
            func skip(_ reason: HushrelayMeetingSkipReason) { skipped.append(HushrelayMeetingSkip(path: path, reason: reason)) }
            guard decisions.count < Limit.items else { skip(.overLimit); continue }
            guard let raw = value as? String else { skip(.badEntry); continue }
            let text = HushrelayWordsText.cleanWrite(raw)
            if let problem = bodyProblem(text, limit: Limit.itemLength) { skip(problem); continue }
            guard keys.insert(bodyKey(text)).inserted else { skip(.duplicate); continue }
            decisions.append(text)
        }
        return decisions
    }

    private static func readNextSteps(_ entries: NSArray, skipped: inout [HushrelayMeetingSkip]) -> [HushrelayMeetingNextStep] {
        var steps: [HushrelayMeetingNextStep] = []
        var keys: Set<String> = []
        for (index, value) in entries.enumerated() {
            let path = "summary.nextSteps[\(index)]"
            func skip(_ reason: HushrelayMeetingSkipReason) { skipped.append(HushrelayMeetingSkip(path: path, reason: reason)) }
            guard steps.count < Limit.items else { skip(.overLimit); continue }
            guard let entry = value as? NSDictionary, let raw = entry.value(for: "text") as? String else {
                skip(.badEntry)
                continue
            }
            let text = HushrelayWordsText.cleanWrite(raw)
            if let problem = bodyProblem(text, limit: Limit.itemLength) { skip(problem); continue }
            guard keys.insert(bodyKey(text)).inserted else { skip(.duplicate); continue }
            var step = HushrelayMeetingNextStep(text: text)
            for field in entry.stringKeys where field != "text" {
                if field == "owner" {
                    if let owner = lineString(entry.value(for: field), limit: Limit.owner) {
                        step.owner = owner
                    } else {
                        skipped.append(HushrelayMeetingSkip(path: path + ".owner", reason: .badField))
                    }
                } else {
                    skipped.append(HushrelayMeetingSkip(path: path + "." + field, reason: .unknownField))
                }
            }
            steps.append(step)
        }
        return steps
    }

    private static func readSummarizer(
        _ value: Any?,
        hasSummary: Bool,
        skipped: inout [HushrelayMeetingSkip]
    ) -> HushrelayMeetingSummarizer {
        let missing = HushrelayMeetingSummarizer(engine: hasSummary ? .unknown : .none)
        guard let value else { return missing }
        guard let object = value as? NSDictionary else {
            skipped.append(HushrelayMeetingSkip(path: "summarizer", reason: .badField))
            return HushrelayMeetingSummarizer(engine: .unknown)
        }
        var summarizer = missing
        for key in object.stringKeys where key != "engine" && key != "model" {
            skipped.append(HushrelayMeetingSkip(path: "summarizer." + key, reason: .unknownField))
        }
        if let raw = object.value(for: "engine") as? String, let engine = HushrelayMeetingEngine(rawValue: raw), engine != .unknown {
            summarizer.engine = engine
        } else {
            summarizer.engine = .unknown
            skipped.append(HushrelayMeetingSkip(path: "summarizer.engine", reason: .badField))
        }
        if let model = object.value(for: "model") {
            if let text = lineString(model, limit: Limit.model) {
                summarizer.model = text
            } else {
                skipped.append(HushrelayMeetingSkip(path: "summarizer.model", reason: .badField))
            }
        }
        return summarizer
    }

    private static func readChapters(_ entries: NSArray, skipped: inout [HushrelayMeetingSkip]) -> [HushrelayMeetingChapter] {
        var chapters: [HushrelayMeetingChapter] = []
        for (index, value) in entries.enumerated() {
            let path = "chapters[\(index)]"
            func skip(_ reason: HushrelayMeetingSkipReason) { skipped.append(HushrelayMeetingSkip(path: path, reason: reason)) }
            guard chapters.count < Limit.chapters else { skip(.overLimit); continue }
            guard let entry = value as? NSDictionary,
                  let rawTitle = entry.value(for: "title") as? String,
                  let startMs = wholeNumber(entry.value(for: "startMs")) else {
                skip(.badEntry)
                continue
            }
            let title = HushrelayWordsText.cleanLine(rawTitle)
            if let problem = lineProblem(title, limit: Limit.chapterTitle) { skip(problem); continue }
            guard (0...Limit.timeMs).contains(startMs), startMs > (chapters.last?.startMs ?? -1) else {
                skip(.badTiming)
                continue
            }
            var chapter = HushrelayMeetingChapter(title: title, startMs: startMs)
            for field in entry.stringKeys where field != "title" && field != "startMs" {
                if field == "summary" {
                    if let summary = entry.value(for: field) as? String {
                        let text = HushrelayWordsText.cleanLine(summary)
                        if !HushrelayWordsText.hasHidden(text), HushrelayWordsText.length(text) <= Limit.chapterSummary {
                            chapter.summary = text
                            continue
                        }
                    }
                    skipped.append(HushrelayMeetingSkip(path: path + ".summary", reason: .badField))
                } else {
                    skipped.append(HushrelayMeetingSkip(path: path + "." + field, reason: .unknownField))
                }
            }
            chapters.append(chapter)
        }
        return chapters
    }

    // MARK: Version 2

    /// The first rule a tag (cleaned as a line) breaks: it needs no letter, only something.
    static func tagProblem(_ tag: String) -> HushrelayMeetingSkipReason? {
        if HushrelayWordsText.hasHidden(tag) { return .hiddenCharacters }
        if tag.isEmpty { return .noLetters }
        if HushrelayWordsText.length(tag) > Limit.tag { return .tooLong }
        return nil
    }

    private static func readTags(_ entries: NSArray, skipped: inout [HushrelayMeetingSkip]) -> [String] {
        var tags: [String] = []
        var keys: Set<String> = []
        for (index, value) in entries.enumerated() {
            let path = "tags[\(index)]"
            func skip(_ reason: HushrelayMeetingSkipReason) { skipped.append(HushrelayMeetingSkip(path: path, reason: reason)) }
            guard tags.count < Limit.tags else { skip(.overLimit); continue }
            guard let raw = value as? String else { skip(.badEntry); continue }
            let tag = HushrelayWordsText.cleanLine(raw)
            if let problem = tagProblem(tag) { skip(problem); continue }
            guard keys.insert(bodyKey(tag)).inserted else { skip(.duplicate); continue }
            tags.append(tag)
        }
        return tags
    }

    private static func readMoments(
        _ entries: NSArray, durationMs: Int, decisions: [String], skipped: inout [HushrelayMeetingSkip]
    ) -> [HushrelayMeetingMoment] {
        var moments: [HushrelayMeetingMoment] = []
        let decided = Set(decisions.map(bodyKey))
        for (index, value) in entries.enumerated() {
            let path = "moments[\(index)]"
            func skip(_ reason: HushrelayMeetingSkipReason) { skipped.append(HushrelayMeetingSkip(path: path, reason: reason)) }
            guard moments.count < Limit.moments else { skip(.overLimit); continue }
            let entry = value as? NSDictionary
            let rawText = entry?.value(for: "text")
            guard let entry, let atMs = wholeNumber(entry.value(for: "atMs")), atMs >= 0,
                  let kind = (entry.value(for: "kind") as? String).flatMap(HushrelayMeetingMoment.Kind.init(rawValue:)),
                  rawText == nil || rawText is String, !(kind == .decision && rawText == nil) else {
                skip(.badEntry)
                continue
            }
            var text: String?
            if let raw = rawText as? String {
                let cleaned = HushrelayWordsText.cleanLine(raw)
                if let problem = lineProblem(cleaned, limit: Limit.momentText) { skip(problem); continue }
                text = cleaned
            }
            guard (0...durationMs).contains(atMs), atMs >= (moments.last?.atMs ?? 0) else { skip(.badTiming); continue }
            if kind == .decision, !decided.contains(bodyKey(text ?? "")) { skip(.badEntry); continue }
            for field in entry.stringKeys where !["atMs", "kind", "text"].contains(field) {
                skipped.append(HushrelayMeetingSkip(path: path + "." + field, reason: .unknownField))
            }
            moments.append(HushrelayMeetingMoment(atMs: atMs, kind: kind, text: text))
        }
        return moments
    }

    // MARK: Values

    /// `JSONSerialization` makes booleans and numbers both `NSNumber`; only a CFBoolean is a boolean.
    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// A number (never a boolean) that is whole: `1.0` is 1; `"1"`, `true` and `1.5` aren't.
    private static func wholeNumber(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded() else { return nil }
        return Int(exactly: double) ?? (double > 0 ? Int.max : Int.min)
    }
}

private extension NSDictionary {
    func value(for key: String) -> Any? {
        object(forKey: key as NSString)
    }

    /// Every key, as written (JSON keys are always strings).
    var stringKeys: [String] {
        allKeys.compactMap { ($0 as? NSString).map { String($0) } }
    }
}
