import XCTest
@testable import Hushrelay

private func queued(_ id: String, at utcMs: Int, lines: [String] = ["We agreed to ship the beta on Friday."]) -> StoredMeeting {
    var meeting = HushrelayMeeting(id: id, start: HushrelayMeetingStart(utcMs: utcMs, offsetSeconds: 0), durationMs: 60_000)
    meeting.segments = lines.enumerated().compactMap { index, text in
        MeetingPipeline.segment(startMs: index * 5_000, endMs: index * 5_000 + 4_000, heard: text, language: "en-US")
    }
    return StoredMeeting(meeting: meeting, status: .queued)
}

/// A summary written while the person edits the meeting, the template name a file carries, and
/// summaries asked for while another is being written.
final class MeetingSummaryKeepTests: XCTestCase {
    private let speech = [
        "Yesterday I finished the login screen and today I start on the settings page.",
        "We agreed to ship the beta on Friday and to skip the extra polish pass.",
    ]

    /// `tests/fixtures/hushrelay-meeting/`, a folder resource of this target.
    private var folder: URL { Bundle(for: Self.self).url(forResource: "hushrelay-meeting", withExtension: nil)! }

    private func fixture(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent(name))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func written(_ source: StoredMeeting, templateName: String? = nil) async throws -> StoredMeeting {
        let done = await MeetingPipeline.summarize(source, generator: StubNotes(), unavailableReason: nil, templateName: templateName)
        return try XCTUnwrap(done)
    }

    func testTagsBookmarkLabelsAndVoiceNamesChangedWhileTheSummaryIsWrittenKeepTheSummary() async throws {
        var source = queued("a", at: 1_000, lines: speech)
        source.meeting.moments = [MeetingMoment(atMs: 1_000, kind: .bookmark)]
        source.voices = [MeetingVoice(number: 1)]
        source.meeting.segments[0].speaker = "s1"
        let summary = try await written(source)

        var edited = source
        edited.meeting.tags = ["Acme"]
        edited.moments[0].text = "Pricing"
        edited.voices[0].name = "Maya"
        edited.meeting.segments[0].speaker = nil
        let kept = try XCTUnwrap(MeetingPipeline.keep(summary, from: source, in: edited), "an edit is never a reason to drop the summary")
        XCTAssertEqual(kept.status, .complete, "nothing stays in Summary to write")
        XCTAssertEqual(kept.meeting.summary, summary.meeting.summary)
        XCTAssertEqual(kept.meeting.summarizer, summary.meeting.summarizer)
        XCTAssertEqual(kept.meeting.tags, ["Acme"])
        XCTAssertEqual(kept.moments.first?.text, "Pricing")
        XCTAssertEqual(kept.voices.first?.name, "Maya")
        XCTAssertNil(kept.meeting.segments[0].speaker)
    }

    func testAMeetingUndoneReplacedOrWrittenAgainMeanwhileTakesNoSummary() async throws {
        let source = queued("a", at: 1_000, lines: speech)
        let summary = try await written(source)
        XCTAssertNil(MeetingPipeline.keep(summary, from: source, in: nil), "undone or deleted")
        var replaced = source
        replaced.meeting.segments[1].text = "Something else entirely."
        XCTAssertNil(MeetingPipeline.keep(summary, from: source, in: replaced), "replaced by another file's transcript")
        var rewritten = source
        rewritten.meeting.summary = HushrelayMeetingSummary(text: "Another summary.")
        rewritten.status = .complete
        XCTAssertNil(MeetingPipeline.keep(summary, from: source, in: rewritten), "a summary written meanwhile stays")
    }

    func testTheFileNamesTheTemplateItsSummaryWasWrittenWithAndANewSummaryClearsAStaleName() async throws {
        let recipe = try XCTUnwrap(MeetingRecipe(name: "Risks", prompt: "List the risks raised."))
        XCTAssertEqual(MeetingTemplate.preset(.standup).fileName, "Stand-up")
        XCTAssertEqual(MeetingTemplate.recipe(recipe).fileName, "Risks")

        var stale = try await written(queued("a", at: 1_000, lines: speech), templateName: "Stand-up")
        XCTAssertEqual(stale.meeting.templateName, "Stand-up")
        let file = try XCTUnwrap(String(data: try HushrelayMeetingWriter.write(stale.meeting, appVersion: "1.0").data, encoding: .utf8))
        XCTAssertTrue(file.contains("\"version\": 2"), file)
        XCTAssertTrue(file.contains("\"templateName\": \"Stand-up\""), file)

        stale.meeting.summary?.text = "The old summary."
        let again = try await written(stale, templateName: "Risks")
        XCTAssertEqual(again.meeting.templateName, "Risks", "written again with another template names it")
        let plain = try await written(again)
        XCTAssertNil(plain.meeting.templateName, "written again with no template names none")

        let busy = StubNotes()
        busy.unavailableOn = [0]
        let deferred = await MeetingPipeline.summarize(again, generator: busy, unavailableReason: nil, templateName: "Lecture")
        XCTAssertNil(deferred, "no new summary leaves the name the summary it has was written with")
    }

    /// Every preset's English name in the shared fixture is the one the Mac writes.
    func testEveryPresetsFileNameIsTheSharedOne() throws {
        let presets = try XCTUnwrap(try fixture("template-name.json")["presets"] as? [[String: Any]])
        XCTAssertEqual(presets.count, MeetingPreset.allCases.count)
        for entry in presets {
            let preset = try XCTUnwrap(MeetingPreset(rawValue: try XCTUnwrap(entry["ios"] as? String)))
            XCTAssertEqual(preset.fileName, entry["name"] as? String)
        }
    }

    /// The shared write cases: a template name is written in a version 2 file, and none is written once cleared.
    func testTheSharedTemplateNameWriteCases() throws {
        let cases = try XCTUnwrap(try fixture("template-name.json")["write"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for entry in cases {
            let name = try XCTUnwrap(entry["name"] as? String)
            let data = try Data(contentsOf: folder.appendingPathComponent(try XCTUnwrap(entry["file"] as? String)))
            guard case .read(var file) = HushrelayMeetingReader.read(data) else { return XCTFail(name) }
            file.meeting.templateName = entry["templateName"] as? String
            let back = HushrelayMeetingReader.read(try HushrelayMeetingWriter.write(file.meeting, appVersion: "1.0").data)
            guard case .read(let reread) = back else { return XCTFail(name) }
            let expect = try XCTUnwrap(entry["expect"] as? [String: Any])
            XCTAssertEqual(reread.version, expect["version"] as? Int, name)
            XCTAssertEqual(reread.meeting.templateName, expect["templateName"] as? String, name)
        }
    }

    @MainActor
    func testAnImportFinishingWhileAnotherSummaryIsWrittenHasItsSummaryWrittenNext() async {
        var meetings = [queued("recorded", at: 1_000)]
        var order: [String] = []
        let queue = MeetingSummaryQueue()
        await queue.drain(busy: false, meetings: { meetings }) { stored in
            order.append(stored.id)
            if stored.id == "recorded" {
                // The import finishes while this summary is written, and asks for its own.
                meetings.append(queued("imported", at: 500))
                await queue.drain(busy: true, meetings: { meetings }) { _ in XCTFail("one at a time"); return true }
            }
            meetings.removeAll { $0.id == stored.id }
            return true
        }
        XCTAssertEqual(order, ["recorded", "imported"], "read again after each, so the import's summary follows")
        XCTAssertFalse(queue.waiting)
    }

    @MainActor
    func testSummariesAskedForWhileOneIsWrittenAgainWaitForItAndAModelThatCantAnswerStopsTheQueue() async {
        let queue = MeetingSummaryQueue()
        var meetings = [queued("imported", at: 1_000), queued("later", at: 2_000)]
        await queue.drain(busy: true, meetings: { meetings }) { _ in XCTFail("busy"); return true }
        XCTAssertTrue(queue.waiting, "asked while Summarize again ran: the caller drains it when that is done")

        var asked: [String] = []
        await queue.drain(busy: false, meetings: { meetings }) { stored in
            asked.append(stored.id)
            return false
        }
        XCTAssertEqual(asked, ["imported"], "the model can't answer now: the rest stay queued")
        XCTAssertFalse(queue.waiting)

        asked = []
        await queue.drain(busy: false, meetings: { meetings }) { stored in
            asked.append(stored.id)
            return true
        }
        XCTAssertEqual(asked, ["imported", "later"], "a meeting still queued after its try is not tried twice in one pass")
        meetings = []
    }

    /// Simplified Chinese reviews every string (none left needing review) and calls a transcript 转录
    /// throughout, in the app's and the widget's catalogs.
    func testChineseStringsAreReviewedAndSayTranscriptOneWay() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let catalogs = ["HushrelayMobile/Localizable.xcstrings", "HushrelayWidgets/Localizable.xcstrings"]
        guard FileManager.default.fileExists(atPath: ios.appendingPathComponent(catalogs[0]).path) else {
            throw XCTSkip("the source catalogs are not on this machine")
        }
        for catalog in catalogs {
            let data = try Data(contentsOf: ios.appendingPathComponent(catalog))
            let strings = try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["strings"] as? [String: Any])
            for (key, entry) in strings {
                let chinese = ((entry as? [String: Any])?["localizations"] as? [String: Any])?["zh-Hans"] as? [String: Any]
                guard let unit = chinese?["stringUnit"] as? [String: Any] else { continue }
                XCTAssertEqual(unit["state"] as? String, "translated", "\(catalog): \(key)")
                XCTAssertFalse((unit["value"] as? String ?? "").contains("转写"), "\(catalog): \(key)")
            }
        }
    }
}
