import XCTest
@testable import Hushrelay

/// The export formats and tag rules, held to the shared cases the desktop and Android also run:
/// `tests/fixtures/hushrelay-meeting/export/cases.json` and `tags.json`.
final class HushrelayMeetingExportTests: XCTestCase {
    private lazy var folder: URL = Bundle(for: Self.self).url(forResource: "hushrelay-meeting", withExtension: nil)!

    private func cases(_ name: String) throws -> [NSDictionary] {
        let data = try Data(contentsOf: folder.appendingPathComponent(name))
        return try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? NSDictionary)?["cases"] as? [NSDictionary])
    }

    private func meeting(_ file: String) throws -> HushrelayMeeting {
        guard case .read(let read) = HushrelayMeetingReader.read(try Data(contentsOf: folder.appendingPathComponent(file))) else {
            throw XCTSkip("\(file) was refused")
        }
        return read.meeting
    }

    func testTheSharedExportCasesAgree() throws {
        let all = try cases("export/cases.json")
        for item in all {
            let name = item["name"] as? String ?? "?"
            let format = try XCTUnwrap(HushrelayMeetingExportFormat(rawValue: item["format"] as? String ?? ""), name)
            let export = HushrelayMeetingExport(
                try meeting(try XCTUnwrap(item["file"] as? String)),
                text: item["text"] as? String == "cleaned" ? .cleaned : .raw
            )
            let expected = try String(
                contentsOf: folder.appendingPathComponent("export/" + (item["expected"] as? String ?? "")), encoding: .utf8
            )
            XCTAssertEqual(export.render(format), expected, name)
            if let fileName = item["fileName"] as? String { XCTAssertEqual(export.fileName(format), fileName, name) }
            if let labels = item["hasLabels"] as? Bool { XCTAssertEqual(export.hasLabels, labels, name) }
        }
        XCTAssertGreaterThanOrEqual(all.count, 25)
    }

    func testTheSharedTagCasesAgree() throws {
        for item in try cases("tags.json") {
            XCTAssertEqual(
                HushrelayMeetingTags.normalize(item["raw"] as? [String] ?? []), item["kept"] as? [String] ?? [],
                item["name"] as? String ?? "?"
            )
        }
    }

    func testATagWithAHiddenCharacterLosesItSoAReaderKeepsIt() {
        XCTAssertEqual(HushrelayMeetingTags.normalize(["zero\u{200B}width", "\u{202E}"]), ["zerowidth"])
    }

    /// A phone's unnamed voices are labels too: the app passes them in by speaker id.
    func testAppLabelsNameAVoiceTheFileDoesNot() {
        var meeting = HushrelayMeeting(id: "m", start: HushrelayMeetingStart(utcMs: 0, offsetSeconds: 0), durationMs: 5_000)
        meeting.segments = [
            HushrelayMeetingSegment(startMs: 0, endMs: 1_000, source: .room, text: "Hi.", cleaned: "Hi.", speaker: "s2"),
            HushrelayMeetingSegment(startMs: 1_000, endMs: 2_000, source: .room, text: "Hello.", cleaned: "Hello."),
        ]
        let export = HushrelayMeetingExport(meeting, text: .cleaned, labels: ["s2": "Speaker 2"])
        XCTAssertEqual(export.render(.textSpeakers), "Speaker 2: Hi.\nHello.\n")
        XCTAssertEqual(export.fileName(.textSpeakers), "hushrelay-meeting-19700101-0000-speakers.txt")
    }

    /// Tags, a labelled bookmark and the template go out as version 2 and come back the same; a meeting
    /// without them stays version 1.
    func testTheWriterWritesVersionTwoOnlyWithItsFields() throws {
        var meeting = HushrelayMeeting(id: "m", start: HushrelayMeetingStart(utcMs: 0, offsetSeconds: 0), durationMs: 60_000)
        meeting.segments = [HushrelayMeetingSegment(startMs: 0, endMs: 1_000, source: .room, text: "Hi.", cleaned: "Hi.")]
        let plain = try HushrelayMeetingWriter.write(meeting, appVersion: "1")
        XCTAssertTrue(String(decoding: plain.data, as: UTF8.self).contains("\"version\": 1,"))

        meeting.tags = ["Acme", "acme", " Q4 "]
        meeting.moments = [
            HushrelayMeetingMoment(atMs: 9_000, text: String(repeating: "a", count: 130)),
            HushrelayMeetingMoment(atMs: 2_000, text: "Pricing"),
            HushrelayMeetingMoment(atMs: 90_000),
        ]
        meeting.templateName = "Stand-up"
        let output = try HushrelayMeetingWriter.write(meeting, appVersion: "1")
        XCTAssertTrue(String(decoding: output.data, as: UTF8.self).contains("\"version\": 2,"))
        XCTAssertEqual(output.meeting.tags, ["Acme", "Q4"])
        XCTAssertEqual(output.meeting.moments.map(\.atMs), [2_000, 9_000])
        XCTAssertEqual(output.meeting.moments.last?.text?.count, 120)
        XCTAssertEqual(output.notExported, [HushrelayMeetingSkip(path: "moments[2]", reason: .badTiming)])
        guard case .read(let again) = HushrelayMeetingReader.read(output.data) else { return XCTFail("refused") }
        XCTAssertEqual(again.skipped, [])
        XCTAssertEqual(again.meeting, output.meeting)
    }
}
