import XCTest
@testable import Hushrelay

/// Every shared case in `tests/fixtures/hushrelay-meeting/` (read in place, a folder resource of this
/// target): `read.json`, and `hushrelay-meeting.schema.json` against the files a writer makes. The
/// iPhone's writer is also read back through its own reader and compared with the phone fixture.
/// `merge.json` and `write.json` are not in the spec's first merge, so they aren't run.
/// Each test prints `HUSHRELAY-MEETING <file>: <passed>/<run>`.
final class HushrelayMeetingSharedCasesTests: XCTestCase {
    private lazy var folder: URL = Bundle(for: Self.self).url(forResource: "hushrelay-meeting", withExtension: nil)!

    private func load(_ name: String) throws -> NSDictionary {
        let data = try Data(contentsOf: folder.appendingPathComponent(name))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    private static func same(_ expected: Any?, _ actual: Any?) -> Bool {
        guard let expected = expected as AnyObject?, let actual = actual as AnyObject? else { return expected == nil && actual == nil }
        return expected.isEqual(actual)
    }

    // MARK: read.json

    func testReadCases() throws {
        let all = try XCTUnwrap(load("read.json")["cases"] as? [NSDictionary])
        var passed = 0
        for item in all {
            let name = item["name"] as? String ?? "?"
            let data = try Self.bytes(for: item, folder: folder)
            let expect = try XCTUnwrap(item["expect"] as? NSDictionary)
            let problems = Self.compare(HushrelayMeetingReader.read(data), to: expect)
            for problem in problems { XCTFail("\(name): \(problem)") }
            if problems.isEmpty { passed += 1 }
        }
        XCTAssertGreaterThanOrEqual(all.count, 65)
        print("HUSHRELAY-MEETING read.json: \(passed)/\(all.count)")
    }

    private static func bytes(for item: NSDictionary, folder: URL) throws -> Data {
        if let file = item["file"] as? String {
            return try Data(contentsOf: folder.appendingPathComponent(file))
        }
        let recipe = try XCTUnwrap(item["generate"] as? NSDictionary)
        if let base = recipe["base"] as? String, let size = (recipe["padWithSpacesTo"] as? NSNumber)?.intValue {
            let data = try Data(contentsOf: folder.appendingPathComponent(base))
            return data + Data(repeating: 0x20, count: size - data.count)
        }
        let count = try XCTUnwrap((recipe["segmentCount"] as? NSNumber)?.intValue)
        let word = (recipe["textLength"] as? NSNumber).map { String(repeating: "a", count: $0.intValue) } ?? "word"
        var json = "{\"format\": \"hushrelay.meeting\", \"version\": 1, \"id\": \"generated-segments\", "
        json += "\"start\": {\"utcMs\": 1790000000000, \"offsetSeconds\": 0}, \"durationMs\": \(count * 10), \"segments\": ["
        json += (0..<count).map {
            "{\"startMs\": \($0 * 10), \"endMs\": \($0 * 10 + 9), \"source\": \"room\", \"text\": \"\(word)\", \"cleaned\": \"\(word)\"}"
        }.joined(separator: ",")
        return Data((json + "]}").utf8)
    }

    /// The shape the fixtures name: only the keys a reader has.
    static func shape(_ file: HushrelayMeetingFile) -> [String: Any] {
        let meeting = file.meeting
        func omit(_ pairs: [(String, Any?)]) -> [String: Any] {
            Dictionary(uniqueKeysWithValues: pairs.compactMap { pair in pair.1.map { (pair.0, $0) } })
        }
        var start: [String: Any] = ["utcMs": meeting.start.utcMs, "offsetSeconds": meeting.start.offsetSeconds]
        start["timeZone"] = meeting.start.timeZone
        let summary: Any = meeting.summary.map { summary in
            omit([
                ("text", summary.text),
                ("decisions", summary.decisions),
                ("nextSteps", summary.nextSteps.map { omit([("text", $0.text), ("owner", $0.owner)]) }),
                ("generatedAtMs", summary.generatedAtMs),
                ("excerpted", summary.excerpted),
            ])
        } ?? NSNull()
        return omit([
            ("result", "read"),
            ("version", file.version),
            ("newerVersion", file.isNewerVersion),
            ("madeBy", omit([("app", file.madeBy.app), ("version", file.madeBy.version)])),
            ("id", meeting.id),
            ("title", meeting.title),
            ("start", start),
            ("durationMs", meeting.durationMs),
            ("device", omit([("kind", meeting.device.kind?.rawValue), ("model", meeting.device.model), ("os", meeting.device.os)])),
            ("callApp", meeting.callApp),
            ("cleanup", ["method": meeting.cleanup.rawValue]),
            ("speakers", meeting.speakers.map { ["id": $0.id, "name": $0.name] }),
            ("segments", meeting.segments.map {
                omit([
                    ("startMs", $0.startMs), ("endMs", $0.endMs), ("source", $0.source.rawValue),
                    ("text", $0.text), ("cleaned", $0.cleaned), ("speaker", $0.speaker),
                ])
            }),
            ("summarizer", omit([("engine", meeting.summarizer.engine.rawValue), ("model", meeting.summarizer.model)])),
            ("summary", summary),
            ("chapters", meeting.chapters.map { ["title": $0.title, "summary": $0.summary, "startMs": $0.startMs] as [String: Any] }),
            ("chaptersRefined", meeting.chaptersRefined),
            ("tags", meeting.tags),
            ("moments", meeting.moments.map { omit([("atMs", $0.atMs), ("kind", $0.kind.rawValue), ("text", $0.text)]) }),
            ("templateName", meeting.templateName ?? NSNull()),
        ])
    }

    private static func compare(_ result: HushrelayMeetingReadResult, to expect: NSDictionary) -> [String] {
        switch result {
        case .refused(let reason):
            return same(expect["result"], "refused") && same(expect["reason"], reason.rawValue)
                ? [] : ["refused \(reason.rawValue), expected \(expect["result"] ?? "") \(expect["reason"] ?? "")"]
        case .read(let file):
            let actual = shape(file)
            var problems: [String] = []
            for case let key as String in expect.allKeys where !["skipped", "skippedCounts", "segmentCount"].contains(key) {
                if !same(expect[key], actual[key]) {
                    problems.append("\(key): expected \(expect[key] ?? "nil"), got \(actual[key] ?? "nil")")
                }
            }
            if let count = expect["segmentCount"] as? NSNumber, count.intValue != file.meeting.segments.count {
                problems.append("segmentCount: expected \(count), got \(file.meeting.segments.count)")
            }
            if let skipped = expect["skipped"] as? [NSDictionary] {
                let expected = Set(skipped.map { "\($0["path"] ?? "")|\($0["reason"] ?? "")" })
                let got = Set(file.skipped.map { "\($0.path)|\($0.reason.rawValue)" })
                if expected != got {
                    problems.append("skipped: missing \(expected.subtracting(got).sorted()), extra \(got.subtracting(expected).sorted())")
                }
            }
            if let counts = expect["skippedCounts"] as? [String: NSNumber] {
                let got = Dictionary(grouping: file.skipped, by: \.reason.rawValue).mapValues(\.count)
                if got != counts.mapValues(\.intValue) { problems.append("skippedCounts: got \(got)") }
            }
            return problems
        }
    }

    // MARK: The schema and the writer

    func testFixtureFilesPassTheSchema() throws {
        let schema = SchemaCheck(root: try load("hushrelay-meeting.schema.json"))
        for name in ["valid-phone", "valid-desktop", "valid-android", "valid-no-summarizer", "v2-tags-moments"] {
            let data = try Data(contentsOf: folder.appendingPathComponent("files/\(name).hushrelaymeeting"))
            let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
            XCTAssertEqual(schema.errors(in: parsed), [], name)
        }
    }

    /// The phone fixture read, written back, and compared after parsing and dropping `madeBy`.
    func testWritingThePhoneFixtureGivesTheFixture() throws {
        let original = try Data(contentsOf: folder.appendingPathComponent("files/valid-phone.hushrelaymeeting"))
        guard case .read(let file) = HushrelayMeetingReader.read(original) else { return XCTFail("not read") }
        let output = try HushrelayMeetingWriter.write(file.meeting, appVersion: "1.0.0")
        XCTAssertEqual(output.notExported, [])

        var expected = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var written = try XCTUnwrap(JSONSerialization.jsonObject(with: output.data) as? [String: Any])
        expected["madeBy"] = nil
        written["madeBy"] = nil
        XCTAssertEqual(written as NSDictionary, expected as NSDictionary)

        let schema = SchemaCheck(root: try load("hushrelay-meeting.schema.json"))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: output.data) as? NSDictionary)
        XCTAssertEqual(schema.errors(in: parsed), [])
    }

    func testEveryReadableFixtureSurvivesAWriteAndRead() throws {
        let all = try XCTUnwrap(load("read.json")["cases"] as? [NSDictionary])
        var written = 0
        for item in all where item["file"] != nil {
            let data = try Self.bytes(for: item, folder: folder)
            guard case .read(let file) = HushrelayMeetingReader.read(data) else { continue }
            let output = try HushrelayMeetingWriter.write(file.meeting, appVersion: "1.0.0")
            guard case .read(let again) = HushrelayMeetingReader.read(output.data) else {
                XCTFail("\(item["file"] ?? ""): the writer's file was refused")
                continue
            }
            XCTAssertEqual(again.skipped, [], "\(item["file"] ?? "")")
            XCTAssertEqual(again.meeting, output.meeting, "\(item["file"] ?? "")")
            written += 1
        }
        XCTAssertGreaterThan(written, 20)
    }

    func testFileNameIsTheUTCStartNeverTheTitle() {
        XCTAssertEqual(
            HushrelayMeetingWriter.fileName(for: HushrelayMeetingStart(utcMs: 1_790_000_500_000, offsetSeconds: 3600)),
            "hushrelay-meeting-20260921-1421.hushrelaymeeting"
        )
        XCTAssertEqual(
            HushrelayMeetingWriter.fileName(for: HushrelayMeetingStart(utcMs: 0, offsetSeconds: 0)),
            "hushrelay-meeting-19700101-0000.hushrelaymeeting"
        )
        XCTAssertEqual(
            HushrelayMeetingWriter.fileName(for: HushrelayMeetingStart(utcMs: 4_102_444_800_000, offsetSeconds: 0)),
            "hushrelay-meeting-21000101-0000.hushrelaymeeting"
        )
    }
}
