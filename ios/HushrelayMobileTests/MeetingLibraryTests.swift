import XCTest
@testable import Hushrelay

/// Labs › Search meetings, Export as text and subtitles, and Save Markdown to a folder on the iPhone.
final class MeetingLibraryTests: XCTestCase {
    private func stored(_ id: String, title: String? = nil) -> StoredMeeting {
        var meeting = HushrelayMeeting(id: id, start: HushrelayMeetingStart(utcMs: 1_790_000_500_000, offsetSeconds: 3600), durationMs: 65_000)
        meeting.title = title
        meeting.segments = [
            HushrelayMeetingSegment(startMs: 0, endMs: 4_000, source: .room, text: "So um the café budget is late.", cleaned: "So the café budget is late."),
            HushrelayMeetingSegment(startMs: 65_000, endMs: 66_000, source: .room, text: "Ship it Friday.", cleaned: "Ship it Friday.", speaker: "s1"),
        ]
        meeting.summary = HushrelayMeetingSummary(text: "Budget review.", decisions: ["Ship on Friday."])
        meeting.tags = ["Acme"]
        var stored = StoredMeeting(meeting: meeting, status: .complete)
        stored.voices = [MeetingVoice(number: 1, name: "Maya"), MeetingVoice(number: 2)]
        return stored
    }

    // MARK: Search

    func testSearchIgnoresCaseAndAccentsAndSaysWhereItMatched() throws {
        let match = try XCTUnwrap(MeetingSearch.match(stored("a"), query: "CAFE"))
        XCTAssertEqual(match.field, .transcript)
        XCTAssertEqual(match.atMs, 0)
        XCTAssertEqual(match.ranges.map { String(match.text[$0]) }, ["café"])
    }

    func testSearchLooksAtTitleSpeakersTagsAndSummaryFirst() {
        XCTAssertEqual(MeetingSearch.match(stored("a", title: "Weekly sync"), query: "weekly")?.field, .title)
        XCTAssertEqual(MeetingSearch.match(stored("a"), query: "maya")?.field, .speaker)
        XCTAssertEqual(MeetingSearch.match(stored("a"), query: "acme")?.field, .tag)
        XCTAssertEqual(MeetingSearch.match(stored("a"), query: "on friday")?.field, .summary)
        XCTAssertNil(MeetingSearch.match(stored("a"), query: "nowhere"))
        XCTAssertNil(MeetingSearch.match(stored("a"), query: "   "))
    }

    /// The query is words, never a pattern: `.*` finds only `.*`.
    func testSearchMatchesLiterally() {
        XCTAssertNil(MeetingSearch.match(stored("a"), query: ".*"))
        XCTAssertEqual(MeetingSearch.results([stored("a"), stored("b", title: "Other")], query: "other").map(\.0.id), ["b"])
    }

    func testALongLineIsShownFromJustBeforeItsMatchWithEveryMatchMarked() throws {
        let text = String(repeating: "filler ", count: 20) + "budget and budget"
        let match = try XCTUnwrap(MeetingSearch.found(text, "budget", .transcript, context: 10))
        XCTAssertTrue(match.text.hasPrefix("…"))
        XCTAssertEqual(match.ranges.count, 2)
    }

    // MARK: Export

    func testAnExportReadsAsThePersonReadsItWithTheirVoicesNamed() {
        let document = MeetingTextExport.document(stored("a"))
        XCTAssertEqual(document.render(.textSpeakers), "So the café budget is late.\nMaya: Ship it Friday.\n")
        XCTAssertEqual(MeetingTextExport.document(stored("a"), cleaned: false).render(.text).hasPrefix("So um"), true)
        XCTAssertTrue(MeetingTextExport.formats(stored("a")).contains(.textSpeakers))
        var unlabelled = stored("b")
        unlabelled.voices = []
        unlabelled.meeting.segments[1].speaker = nil
        XCTAssertFalse(MeetingTextExport.formats(unlabelled).contains(.textSpeakers))
    }

    func testSeveralMeetingsExportAsOneFileEachNeverByTitle() throws {
        let items = try MeetingTextExport.prepare([stored("a", title: "Secret plans"), stored("b")], format: .srt)
        defer { MeetingTextExport.discard(items) }
        XCTAssertEqual(items.map(\.url.lastPathComponent), ["hushrelay-meeting-20260921-1421.srt", "hushrelay-meeting-20260921-1421-2.srt"])
        XCTAssertTrue(try String(contentsOf: items[0].url, encoding: .utf8).hasPrefix("1\n00:00:00,000 --> 00:00:04,000\n"))
        MeetingTextExport.discard(items)
        XCTAssertFalse(FileManager.default.fileExists(atPath: items[0].url.path))
    }

    func testABookmarkLabelIsOneLineAndAReaderKeepsIt() {
        XCTAssertEqual(MeetingMoments.label("  Pricing\n question "), "Pricing question")
        XCTAssertEqual(MeetingMoments.label(String(repeating: "a", count: 130))?.count, 120)
        XCTAssertNil(MeetingMoments.label("   "))
        XCTAssertNil(MeetingMoments.label("!!!"))
        XCTAssertNil(MeetingMoments.label("\u{202E}flip"))
    }

    // MARK: Save Markdown to a folder

    func testAFinishedMeetingIsSavedToTheChosenFolderOnlyWithTheLabOn() throws {
        let suite = "MeetingLibraryTests-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let export = MeetingAutoExport(suite: suite)
        let labs = MeetingLabs(suite: suite)
        try export.choose(folder)
        XCTAssertEqual(export.folderName, folder.lastPathComponent)

        XCTAssertFalse(export.write(stored("a"), labs: labs))
        labs.autoExport = true
        var queued = stored("a")
        queued.status = .queued
        XCTAssertFalse(export.write(queued, labs: labs))
        XCTAssertTrue(export.write(stored("a"), labs: labs))
        XCTAssertEqual(MeetingAutoExport.fileName(stored("a")), "hushrelay-meeting-20260921-1421-ca978112.md")
        let markdown = try String(contentsOf: folder.appendingPathComponent(MeetingAutoExport.fileName(stored("a"))), encoding: .utf8)
        XCTAssertTrue(markdown.contains("tags:\n  - \"Acme\"\n"))
        XCTAssertTrue(markdown.contains("**Maya** · 01:05\nShip it Friday."))
        export.forget()
        XCTAssertNil(export.folderName)
    }

    /// Two meetings started in the same minute each keep their own file, and a meeting saved again
    /// replaces only its own.
    func testMeetingsStartedInTheSameMinuteNeverReplaceEachOthersFile() throws {
        let suite = "MeetingLibraryTests-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let export = MeetingAutoExport(suite: suite)
        let labs = MeetingLabs(suite: suite)
        try export.choose(folder)
        labs.autoExport = true

        let first = stored("a", title: "First")
        var second = stored("b", title: "Second")
        XCTAssertEqual(first.meeting.start, second.meeting.start)
        XCTAssertTrue(export.write(first, labs: labs))
        XCTAssertTrue(export.write(second, labs: labs))
        second.meeting.tags = ["Later"]
        XCTAssertTrue(export.write(second, labs: labs))

        func saved(_ stored: StoredMeeting) throws -> String {
            try String(contentsOf: folder.appendingPathComponent(MeetingAutoExport.fileName(stored)), encoding: .utf8)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), [
            "hushrelay-meeting-20260921-1421-3e23e816.md", "hushrelay-meeting-20260921-1421-ca978112.md",
        ])
        XCTAssertTrue(try saved(first).contains("# First\n"))
        XCTAssertTrue(try saved(second).contains("# Second\n"))
        XCTAssertTrue(try saved(second).contains("  - \"Later\"\n"))
    }

    // MARK: Tags

    /// A tag removed from its last meeting (or whose last meeting was deleted) has no chip left to clear
    /// it, so it must stop filtering: the list would otherwise be empty.
    func testAFilterNoMeetingHasAnyMoreFiltersNothing() {
        let meetings = [stored("a").meeting]
        XCTAssertEqual(HushrelayMeetingTags.filter("acme", in: meetings), "acme")
        XCTAssertNil(HushrelayMeetingTags.filter("Gone", in: meetings))
        XCTAssertNil(HushrelayMeetingTags.filter("acme", in: []))
        XCTAssertNil(HushrelayMeetingTags.filter(nil, in: meetings))
    }
}
