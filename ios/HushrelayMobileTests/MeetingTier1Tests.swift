import XCTest
@testable import Hushrelay

final class MeetingTimedLinesTests: XCTestCase {
    private func words(_ items: [(String, Int, Int)]) -> [MeetingWord] {
        items.map { MeetingWord(text: $0.0, startMs: $0.1, endMs: $0.2) }
    }

    func testTimedWordsPlaceTheLineAndALongSilenceStartsANewOne() {
        let heard = MeetingHeard(
            text: "Let's ship it. Agreed, Friday.",
            words: words([("Let's", 300, 600), ("ship", 650, 900), ("it.", 950, 1_200), ("Agreed,", 2_600, 3_000), ("Friday.", 3_050, 3_500)])
        )
        let lines = MeetingPipeline.segments(turnStartMs: 10_000, turnEndMs: 14_000, heard: heard, language: "en-US")
        XCTAssertEqual(lines.map(\.text), ["Let's ship it.", "Agreed, Friday."])
        XCTAssertEqual(lines.map(\.startMs), [10_300, 12_600])
        XCTAssertEqual(lines.map(\.endMs), [11_200, 13_500])
    }

    func testWithoutTimedWordsTheTurnIsOneLine() {
        let lines = MeetingPipeline.segments(
            turnStartMs: 5_000, turnEndMs: 9_000, heard: MeetingHeard(text: "We agreed."), language: "en-US"
        )
        XCTAssertEqual(lines.map(\.startMs), [5_000])
        XCTAssertEqual(lines.map(\.endMs), [9_000])
    }

    func testTimingsThatDontSpellWhatWasHeardAreNotTrusted() {
        let heard = MeetingHeard(text: "Ship it Friday.", words: words([("Ship", 0, 300), ("it", 2_000, 2_300)]))
        let lines = MeetingPipeline.segments(turnStartMs: 0, turnEndMs: 4_000, heard: heard, language: "en-US")
        XCTAssertEqual(lines.map(\.text), ["Ship it Friday."])
        XCTAssertEqual(lines.map(\.endMs), [4_000])
    }

    func testTimesNeverLeaveTheTurn() {
        let heard = MeetingHeard(text: "Hello there", words: words([("Hello", -200, 300), ("there", 400, 9_000)]))
        let lines = MeetingPipeline.segments(turnStartMs: 1_000, turnEndMs: 3_000, heard: heard, language: "en-US")
        XCTAssertEqual(lines.first?.startMs, 1_000)
        XCTAssertEqual(lines.first?.endMs, 3_000)
    }

    func testAMomentPointsAtTheLineThatHadBegun() {
        let lines = [(0, 1_000), (2_000, 3_000), (5_000, 6_000)].map {
            HushrelayMeetingSegment(startMs: $0.0, endMs: $0.1, source: .room, text: "a", cleaned: "a")
        }
        XCTAssertNil(MeetingMoments.lineIndex(at: -1, in: lines))
        XCTAssertEqual(MeetingMoments.lineIndex(at: 2_500, in: lines), 1)
        XCTAssertEqual(MeetingMoments.lineIndex(at: 4_000, in: lines), 1, "a bookmark follows what was just said")
        XCTAssertEqual(MeetingMoments.lineIndex(at: 9_000, in: lines), 2)
    }

    func testACallCutOffByTheEndOfBackgroundTimeWaitsInsteadOfBeingSkipped() {
        if #available(iOS 26.0, *) {
            XCTAssertEqual(AppleMeetingNotes.meetingError(CancellationError()), .unavailable)
        }
    }

    func testTheTokenEstimateCountsWritingWithoutSpacesByCharacter() {
        XCTAssertEqual(MeetingTokenEstimate.tokens(in: "会议讨论"), 4)
        XCTAssertEqual(MeetingTokenEstimate.tokens(in: "회의에서"), 4)
        XCTAssertEqual(MeetingTokenEstimate.tokens(in: "hello world"), 4)
        XCTAssertGreaterThan(MeetingTokenEstimate.tokens(in: "Привет мир"), MeetingTokenEstimate.tokens(in: "hello worl"))
    }
}

final class MeetingCalendarTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func event(_ title: String, from: TimeInterval, to: TimeInterval, allDay: Bool = false, invitees: [String] = []) -> MeetingCalendarEvent {
        MeetingCalendarEvent(
            title: title, start: now.addingTimeInterval(from), end: now.addingTimeInterval(to), isAllDay: allDay, invitees: invitees
        )
    }

    func testTheEventHappeningNowWithOtherPeopleNamesTheMeeting() {
        let events = [
            event("Focus time", from: -1_800, to: 1_800),
            event("Roadmap review", from: -300, to: 1_500, invitees: ["Priya Patel"]),
            event("Holiday", from: -36_000, to: 36_000, allDay: true, invitees: ["Sam"]),
            event("Earlier", from: -7_200, to: -3_600, invitees: ["Sam"]),
        ]
        XCTAssertEqual(MeetingCalendarMatch.current(events, now: now)?.title, "Roadmap review")
    }

    func testAnEventAboutToStartCountsAndOneLaterDoesNot() {
        XCTAssertEqual(MeetingCalendarMatch.current([event("Standup", from: 300, to: 1_200)], now: now)?.title, "Standup")
        XCTAssertNil(MeetingCalendarMatch.current([event("Lunch", from: 1_800, to: 3_600)], now: now))
    }

    func testOfTwoWithPeopleTheNearestStartWins() {
        let events = [
            event("Long workshop", from: -5_400, to: 1_800, invitees: ["Eva"]),
            event("Design sync", from: -120, to: 1_800, invitees: ["Sam"]),
        ]
        XCTAssertEqual(MeetingCalendarMatch.current(events, now: now)?.title, "Design sync")
    }

    func testInviteesBecomeFirstNamesOnce() {
        XCTAssertEqual(MeetingCalendarMatch.firstName("Priya Patel"), "Priya")
        XCTAssertEqual(MeetingCalendarMatch.firstName("Patel, Priya"), "Priya")
        XCTAssertEqual(MeetingCalendarMatch.firstName("王小明"), "王小明")
        XCTAssertNil(MeetingCalendarMatch.firstName("  "))
        XCTAssertNil(MeetingCalendarMatch.firstName("1234"))
        XCTAssertEqual(MeetingCalendarMatch.firstNames(["Sam Lee", "sam Ortiz", "Eva", ""]), ["Sam", "Eva"])
        XCTAssertEqual(MeetingCalendarMatch.firstNames((0..<30).map { "Person\($0) X" }).count, MeetingCalendarMatch.maxPeople)
    }

    func testATitleWithNothingToReadIsNotUsed() {
        XCTAssertEqual(MeetingCalendarMatch.title("  Roadmap\nreview "), "Roadmap review")
        XCTAssertNil(MeetingCalendarMatch.title("—"))
    }

    func testUseCalendarIsOffUntilTurnedOn() {
        let suite = "meetings-calendar-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let settings = MeetingCalendarSettings(suite: suite)
        XCTAssertFalse(settings.isEnabled)
        settings.isEnabled = true
        XCTAssertTrue(MeetingCalendarSettings(suite: suite).isEnabled)
    }
}

final class MeetingImportTests: XCTestCase {
    private var root: URL!
    private var store: MeetingStore!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingImportTests-" + UUID().uuidString)
        store = MeetingStore(folder: root.appendingPathComponent("Meetings", isDirectory: true))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func file(id: String = "6a1f5b0e-1c2d-4e3f-8a9b-0c1d2e3f4a5b", title: String) throws -> HushrelayMeetingFile {
        var meeting = HushrelayMeeting(id: id, start: HushrelayMeetingStart(utcMs: 1_790_000_500_000, offsetSeconds: 0), durationMs: 60_000)
        meeting.title = title
        meeting.segments = [HushrelayMeetingSegment(startMs: 0, endMs: 2_000, source: .room, text: "We ship Friday.", cleaned: "We ship Friday.")]
        let written = try HushrelayMeetingWriter.write(meeting, appVersion: "9.0.0")
        guard case .read(let read) = HushrelayMeetingReader.read(written.data) else {
            XCTFail("the writer's file reads back")
            throw CocoaError(.fileReadCorruptFile)
        }
        return read
    }

    func testANewMeetingIsAddedWholeAndMarkedAsAdded() throws {
        let importer = MeetingImport(store: store)
        let incoming = try file(title: "Roadmap review")
        XCTAssertEqual(importer.arrival(of: incoming.meeting), .new)
        guard case .added(let added) = importer.add(incoming, replace: false) else { return XCTFail("added") }
        XCTAssertTrue(added.imported)
        XCTAssertEqual(added.status, .complete)
        XCTAssertEqual(store.all(), [added])
        XCTAssertEqual(importer.arrival(of: incoming.meeting), .alreadyImported)
    }

    func testAMeetingRecordedHereIsAlwaysKept() throws {
        let incoming = try file(title: "From the file")
        var mine = StoredMeeting(meeting: incoming.meeting, status: .complete)
        mine.meeting.title = "Mine"
        try store.save(mine)
        let importer = MeetingImport(store: store)
        XCTAssertEqual(importer.arrival(of: incoming.meeting), .alreadyRecorded)
        XCTAssertEqual(importer.add(incoming, replace: true), .keptYours)
        XCTAssertEqual(store.all().map(\.displayTitle), ["Mine"])
        XCTAssertNil(importer.pendingUndo)
    }

    func testAnEarlierImportIsKeptUnlessReplacedAndUndoPutsItBack() throws {
        let importer = MeetingImport(store: store)
        _ = importer.add(try file(title: "First"), replace: false)
        XCTAssertEqual(importer.add(try file(title: "Second"), replace: false), .keptYours)
        XCTAssertEqual(store.all().map(\.displayTitle), ["First"])

        guard case .added = importer.add(try file(title: "Second"), replace: true) else { return XCTFail("replaced") }
        XCTAssertEqual(store.all().map(\.displayTitle), ["Second"])
        XCTAssertTrue(MeetingImport(store: store).undo(), "undo survives a restart")
        XCTAssertEqual(store.all().map(\.displayTitle), ["First"])
        XCTAssertFalse(importer.undo(), "once")
    }

    func testUndoTakesANewMeetingBackOutAndAnotherAddEndsIt() throws {
        let importer = MeetingImport(store: store)
        _ = importer.add(try file(title: "One"), replace: false)
        XCTAssertEqual(importer.undoable?.displayTitle, "One")
        XCTAssertTrue(importer.undo())
        XCTAssertTrue(store.all().isEmpty)

        _ = importer.add(try file(id: "11111111-2222-4333-8444-555555555555", title: "A"), replace: false)
        _ = importer.add(try file(id: "66666666-7777-4888-8999-000000000000", title: "B"), replace: false)
        XCTAssertTrue(importer.undo())
        XCTAssertEqual(store.all().map(\.displayTitle), ["A"], "only the last Add is undone")
    }

    func testTheUndoRecordStaysInTheFolderThatIsNeverBackedUp() throws {
        let importer = MeetingImport(store: store)
        _ = importer.add(try file(title: "One"), replace: false)
        XCTAssertEqual(importer.undoURL.deletingLastPathComponent().standardizedFileURL, store.folder.standardizedFileURL)
        XCTAssertEqual(try store.folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertEqual(store.all().count, 1, "the record is never read as a meeting")
    }

    func testDeletingTheAddedMeetingEndsItsUndo() throws {
        let importer = MeetingImport(store: store)
        guard case .added(let added) = importer.add(try file(title: "One"), replace: false) else { return XCTFail("added") }
        store.delete(id: added.id)
        importer.forget(added.id)
        XCTAssertNil(importer.pendingUndo)
    }
}

final class MeetingFileOpenTests: XCTestCase {
    func testAMeetingFileOpensAsAMeetingByWhatItHolds() throws {
        let meetingFiles = try FileManager.default.contentsOfDirectory(
            at: try XCTUnwrap(Bundle(for: MeetingFileOpenTests.self).url(forResource: "hushrelay-meeting", withExtension: nil))
                .appendingPathComponent("files"),
            includingPropertiesForKeys: nil
        )
        var meetings = 0
        for url in meetingFiles {
            if case .meeting(.read) = HushrelayInbox.classify(try Data(contentsOf: url)) { meetings += 1 }
        }
        XCTAssertGreaterThan(meetings, 5, "the shared cases that read are meetings")
    }

    func testAWordsFileAndNonsenseStillOpenAsWords() {
        let words = Data(#"{"format": "hushrelay.words", "version": 1, "vocabulary": [{"term": "Rune"}]}"#.utf8)
        if case .words(.read) = HushrelayInbox.classify(words) {} else { XCTFail("a words file") }
        XCTAssertEqual(HushrelayInbox.classify(Data("not json".utf8)), .words(.refused(.notJSON)))
    }

    func testAMeetingFileOfABadVersionIsRefusedAsAMeeting() {
        let data = Data(#"{"format": "hushrelay.meeting", "version": 0}"#.utf8)
        XCTAssertEqual(HushrelayInbox.classify(data), .meeting(.refused(.badVersion)))
    }

    func testTheReviewSheetSaysWhenAndWhereInTheRecordersZone() {
        var meeting = HushrelayMeeting(
            id: "6a1f5b0e-1c2d-4e3f-8a9b-0c1d2e3f4a5b",
            start: HushrelayMeetingStart(utcMs: 1_790_000_500_000, offsetSeconds: 3_600), durationMs: 65_000
        )
        meeting.device = HushrelayMeetingDevice(kind: .mac, model: "Mac15,3", os: nil)
        let file = HushrelayMeetingFile(madeBy: HushrelayMeetingMadeBy(app: "Hushrelay", version: "9.0.0"), meeting: meeting)
        let facts = MeetingReviewSheet.facts(file, here: TimeZone(secondsFromGMT: -18_000)!)
        XCTAssertEqual(facts.count, 5, "start, start here, length, maker, no summary: \(facts)")
        XCTAssertTrue(facts[1].hasSuffix(" here"))
        XCTAssertTrue(facts[2].hasPrefix("1:05"))
        XCTAssertTrue(facts[3].contains("Mac"))
        XCTAssertEqual(MeetingReviewSheet.facts(file, here: TimeZone(secondsFromGMT: 3_600)!).count, 4, "one zone when they agree")
    }
}
