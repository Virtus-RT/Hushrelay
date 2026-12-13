import XCTest
@testable import Hushrelay

final class MeetingAttributionTests: XCTestCase {
    private let voices = [
        MeetingVoice(number: 1, name: "Maya", isRecorder: true),
        MeetingVoice(number: 2),
        MeetingVoice(number: 3, name: "Priya"),
    ]
    private var legend: MeetingSpeakerLegend { MeetingSpeakerLegend(voices: voices) }

    private let lines = [
        MeetingLine(startMs: 5_000, text: "Let's look at the launch plan.", speaker: "s1"),
        MeetingLine(startMs: 12_000, text: "I'll send the deck by Friday.", speaker: "s2"),
        MeetingLine(startMs: 4_510_000, text: "Priya, can you book the room?", speaker: "s1"),
        MeetingLine(startMs: 4_520_000, text: "Sounds good to everyone.", speaker: nil),
    ]

    func testTheTranscriptIsNumberedTimedAndAttributed() {
        XCTAssertEqual(MeetingAttribution.transcript(lines, legend: legend), """
            L1 [00:05] A: Let's look at the launch plan.
            L2 [00:12] B: I'll send the deck by Friday.
            L3 [75:10] A: Priya, can you book the room?
            L4 [75:20] ?: Sounds good to everyone.
            """)
    }

    func testABookmarkedLineIsStarredInTheAttributedTranscript() {
        var marked = lines
        marked[1].bookmarked = true
        XCTAssertEqual(
            MeetingAttribution.transcript(Array(marked.prefix(2)), legend: legend),
            "L1 [00:05] A: Let's look at the launch plan.\nL2 [00:12] B: ★ I'll send the deck by Friday."
        )
    }

    func testTheLegendSaysWhoEachLetterIs() {
        XCTAssertEqual(legend.ownerChoices, ["A", "B", "C", "unassigned"])
        XCTAssertEqual(legend.description, """
            A is Maya, who recorded this meeting.
            B is a participant whose name is not known.
            C is Priya.
            ? is a line whose speaker could not be told apart.
            """)
        XCTAssertTrue(AppleMeetingNotesInstructionsProbe.instructions(legend).contains("A is Maya, who recorded this meeting."))
    }

    func testAnOwnerStaysOnlyWhenTheCitedLineBearsItOut() {
        func owner(_ letter: String, _ line: Int) -> String? {
            MeetingAttribution.verifiedOwner(MeetingCitedStep(text: "x", owner: letter, line: line), lines: lines, legend: legend)
        }
        XCTAssertEqual(owner("B", 2), "Speaker 2", "B said line 2")
        XCTAssertNil(owner("A", 2), "A did not say line 2 and isn't named in it")
        XCTAssertEqual(owner("C", 3), "Priya", "Priya was addressed by name on line 3")
        XCTAssertEqual(owner("A", 3), "Maya (you)")
        XCTAssertNil(owner("B", 4), "nobody can be shown to own an unattributed line")
        XCTAssertNil(owner("B", 0))
        XCTAssertNil(owner("B", 9), "a line number the model made up")
        XCTAssertNil(owner("Z", 2), "a letter outside the legend")
        XCTAssertNil(owner("unassigned", 2))
    }

    func testAddressedMeansTheWholeName() {
        XCTAssertTrue(MeetingAttribution.addresses("priya, can you?", name: "Priya Patel"))
        XCTAssertTrue(MeetingAttribution.addresses("Thanks José.", name: "Jose"))
        XCTAssertFalse(MeetingAttribution.addresses("Priyanka will do it", name: "Priya"))
        XCTAssertFalse(MeetingAttribution.addresses("anything", name: "A"))
    }

    func testTheSummarizerReadsSpeakersAndDropsOwnersItCannotVerify() async throws {
        let stub = StubNotes()
        stub.attributed = { _, _, _ in
            MeetingAttributedNotes(
                topic: "Launch plan",
                summary: "The launch plan was reviewed.",
                decisions: ["Launch on Monday"],
                nextSteps: [
                    MeetingCitedStep(text: "Send the deck", owner: "B", line: 2),
                    MeetingCitedStep(text: "Book the room", owner: "C", line: 3),
                    MeetingCitedStep(text: "Order lunch", owner: "A", line: 2),
                    MeetingCitedStep(text: "Tell finance", owner: "unassigned", line: 1),
                ]
            )
        }
        let summarized = await MeetingSummarizer(generator: stub, legend: legend).summarize(lines)
        let result = try XCTUnwrap(summarized.value)
        XCTAssertEqual(stub.attributedCalls.count, 1)
        XCTAssertTrue(stub.notesCalls.isEmpty)
        XCTAssertTrue(stub.attributedCalls[0].hasPrefix("L1 [00:05] A: "))
        XCTAssertEqual(result.summary.nextSteps, [
            HushrelayMeetingNextStep(text: "Send the deck", owner: "Speaker 2"),
            HushrelayMeetingNextStep(text: "Book the room", owner: "Priya"),
            HushrelayMeetingNextStep(text: "Order lunch", owner: nil),
            HushrelayMeetingNextStep(text: "Tell finance", owner: nil),
        ])
        XCTAssertEqual(result.summary.decisions, ["Launch on Monday"])
    }

    func testWithoutSpeakersTheSummarizerReadsPlainLines() async throws {
        let stub = StubNotes()
        let plain = lines.map { MeetingLine(startMs: $0.startMs, text: $0.text) }
        let summarized = await MeetingSummarizer(generator: stub, legend: legend).summarize(plain)
        XCTAssertNotNil(summarized.value)
        XCTAssertTrue(stub.attributedCalls.isEmpty)
        XCTAssertEqual(stub.notesCalls.count, 1)
    }

    func testAttributedStretchesCountTheLinePrefix() {
        let line = MeetingLine(startMs: 0, text: String(repeating: "a", count: 82), speaker: "s1")
        XCTAssertEqual(MeetingSummarizer.stretches(of: Array(repeating: line, count: 10), maxTokens: 300).count, 1)
        XCTAssertEqual(
            MeetingSummarizer.stretches(of: Array(repeating: line, count: 10), maxTokens: 300, overhead: MeetingAttribution.lineOverhead).count,
            2
        )
    }

    func testFinishUsesTheMeetingsVoices() async throws {
        var meeting = HushrelayMeeting(id: "abc-1", start: HushrelayMeetingStart(utcMs: 1_790_000_500_000, offsetSeconds: 0), durationMs: 0)
        meeting.segments = lines.map {
            HushrelayMeetingSegment(startMs: $0.startMs, endMs: $0.startMs + 4_000, source: .room, text: $0.text, cleaned: $0.text, speaker: $0.speaker)
        }
        let stub = StubNotes()
        stub.attributed = { _, _, _ in
            MeetingAttributedNotes(topic: "Launch", summary: "Launch was planned.", decisions: [], nextSteps: [
                MeetingCitedStep(text: "Send the deck", owner: "B", line: 2),
            ])
        }
        var stored = StoredMeeting(meeting: meeting, status: .queued, voices: voices)
        stored.moments = [MeetingMoment(atMs: 12_500)]
        let doneOutcome = await MeetingPipeline.summarize(stored, generator: stub, unavailableReason: nil)
        let done = try XCTUnwrap(doneOutcome)
        XCTAssertEqual(done.meeting.summary?.nextSteps.first?.owner, "Speaker 2")
        XCTAssertEqual(stub.attributedCalls.count, 1)
        XCTAssertTrue(stub.attributedCalls[0].contains("L2 [00:12] B: ★ I'll send the deck"), "speakers and bookmarks reach the model together")
        XCTAssertEqual(done.status, .complete)
    }
}

#if canImport(FoundationModels)
import FoundationModels

enum AppleMeetingNotesInstructionsProbe {
    static func instructions(_ legend: MeetingSpeakerLegend) -> String {
        if #available(iOS 26.0, *) { return AppleMeetingNotes.attributedInstructions(legend: legend) }
        return legend.description
    }
}

@available(iOS 26.0, *)
final class AppleAttributedSchemaTests: XCTestCase {
    func testTheSchemaBuildsForAnyLegend() throws {
        let legend = MeetingSpeakerLegend(voices: [MeetingVoice(number: 1), MeetingVoice(number: 2, name: "Priya")])
        XCTAssertNoThrow(try AppleMeetingNotes.attributedSchema(legend: legend, lineCount: 12))
        XCTAssertNoThrow(try AppleMeetingNotes.attributedSchema(legend: legend, lineCount: 0))
    }
}
#else
enum AppleMeetingNotesInstructionsProbe {
    static func instructions(_ legend: MeetingSpeakerLegend) -> String { legend.description }
}
#endif

final class MeetingLiveChaptersTests: XCTestCase {
    func testTheFirstTopicOpensTheFirstChapterAtTheStart() {
        var chapters = MeetingLiveChapters()
        XCTAssertTrue(chapters.merge(topic: "Launch plan", summary: "The plan.", startMs: 30_000, endMs: 180_000))
        XCTAssertEqual(chapters.chapters, [HushrelayMeetingChapter(title: "Launch plan", summary: "The plan.", startMs: 0)])
        XCTAssertEqual(chapters.coveredMs, 180_000)
    }

    func testANewTopicNeedsTwoPassesAndTheMinimumLength() {
        var chapters = MeetingLiveChapters()
        chapters.merge(topic: "Launch plan", summary: "", startMs: 0, endMs: 180_000)
        XCTAssertFalse(chapters.merge(topic: "Hiring budget", summary: "", startMs: 180_000, endMs: 360_000), "one pass away is pending")
        XCTAssertEqual(chapters.chapters.count, 1)
        XCTAssertTrue(chapters.merge(topic: "Hiring budget numbers", summary: "", startMs: 360_000, endMs: 540_000))
        XCTAssertEqual(chapters.chapters.map(\.title), ["Launch plan", "Hiring budget"])
        XCTAssertEqual(chapters.chapters[1].startMs, 180_000, "dated by the first pass away")
    }

    func testTheSameTopicStays() {
        var chapters = MeetingLiveChapters()
        chapters.merge(topic: "Launch plan", summary: "", startMs: 0, endMs: 180_000)
        chapters.merge(topic: "Launch plan risks", summary: "", startMs: 180_000, endMs: 360_000)
        chapters.merge(topic: "The launch plan", summary: "", startMs: 360_000, endMs: 540_000)
        XCTAssertEqual(chapters.chapters.count, 1)
    }

    func testADepartureTooSoonWaits() {
        var chapters = MeetingLiveChapters()
        chapters.merge(topic: "Launch plan", summary: "", startMs: 0, endMs: 30_000)
        chapters.merge(topic: "Hiring budget", summary: "", startMs: 30_000, endMs: 60_000)
        XCTAssertFalse(chapters.merge(topic: "Hiring budget", summary: "", startMs: 60_000, endMs: 90_000))
        XCTAssertEqual(chapters.chapters.count, 1, "a chapter lasts at least 90 s")
    }

    func testStopOpensADepartureStillWaiting() {
        var chapters = MeetingLiveChapters()
        chapters.merge(topic: "Launch plan", summary: "", startMs: 0, endMs: 180_000)
        chapters.merge(topic: "Hiring budget", summary: "", startMs: 180_000, endMs: 360_000)
        XCTAssertTrue(chapters.close())
        XCTAssertEqual(chapters.chapters.map(\.title), ["Launch plan", "Hiring budget"])
    }

    func testTopicsAndSummariesAreTrimmed() {
        XCTAssertEqual(MeetingLiveChapters.cleanTopic("\"The very long topic name that keeps going on\""), "The very long topic name that")
        let summary = MeetingLiveChapters.cleanSummary(String(repeating: "word ", count: 60))
        XCTAssertLessThanOrEqual(summary.count, MeetingLiveChapters.maxSummaryCharacters + 1)
        XCTAssertTrue(summary.hasSuffix("…"))
    }
}

final class MeetingLivePlanTests: XCTestCase {
    private let open = MeetingLiveConditions(isForeground: true, thermal: .nominal, isLowPower: false)

    func testAPassIsDueOnlyInTheForegroundWhenCool() {
        let plan = MeetingLivePlan()
        XCTAssertTrue(plan.due(coveredMs: 0, timelineMs: 180_000, freshWords: 50, conditions: open))
        var background = open
        background.isForeground = false
        XCTAssertFalse(plan.due(coveredMs: 0, timelineMs: 180_000, freshWords: 50, conditions: background))
        XCTAssertNotNil(background.pauseReason)
        for hot in [ProcessInfo.ThermalState.serious, .critical] {
            var conditions = open
            conditions.thermal = hot
            XCTAssertFalse(plan.due(coveredMs: 0, timelineMs: 180_000, freshWords: 50, conditions: conditions))
        }
        var fair = open
        fair.thermal = .fair
        XCTAssertTrue(plan.due(coveredMs: 0, timelineMs: 180_000, freshWords: 50, conditions: fair))
        var lowPower = open
        lowPower.isLowPower = true
        XCTAssertFalse(plan.due(coveredMs: 0, timelineMs: 180_000, freshWords: 50, conditions: lowPower))
    }

    func testAPassNeedsNewTimeAndWords() {
        let plan = MeetingLivePlan()
        XCTAssertFalse(plan.due(coveredMs: 0, timelineMs: 179_000, freshWords: 500, conditions: open))
        XCTAssertFalse(plan.due(coveredMs: 0, timelineMs: 500_000, freshWords: 39, conditions: open))
        XCTAssertFalse(plan.due(coveredMs: 400_000, timelineMs: 500_000, freshWords: 500, conditions: open))
    }

    func testFailuresBackOffAndTheHourlyBudgetHolds() {
        var plan = MeetingLivePlan()
        plan.record(succeeded: false, timelineMs: 180_000)
        XCTAssertFalse(plan.due(coveredMs: 0, timelineMs: 200_000, freshWords: 50, conditions: open))
        XCTAssertTrue(plan.due(coveredMs: 0, timelineMs: 240_000, freshWords: 50, conditions: open))

        var busy = MeetingLivePlan()
        for index in 0..<MeetingLivePlan.passesPerHour { busy.record(succeeded: true, timelineMs: index * 1_000) }
        XCTAssertFalse(busy.due(coveredMs: 0, timelineMs: 200_000, freshWords: 50, conditions: open))
        XCTAssertTrue(busy.due(coveredMs: 0, timelineMs: 3_700_000, freshWords: 50, conditions: open))
    }

    func testTheWindowIsTheNewestLinesThatFit() {
        let lines = (0..<10).map { MeetingLine(startMs: $0 * 10_000, text: "line \($0) " + String(repeating: "x", count: 30)) }
        let window = MeetingLivePlan.window(lines, coveredMs: 30_000, maxCharacters: 120)
        XCTAssertEqual(window?.startMs, 70_000, "older backlog is skipped")
        XCTAssertEqual(window?.transcript.split(separator: "\n").count, 3)
        XCTAssertNil(MeetingLivePlan.window(lines, coveredMs: 200_000))
        XCTAssertEqual(MeetingLivePlan.freshWords(lines, coveredMs: 80_000), 6)
    }

    func testLiveNotesGatherDecisionsAndStepsWithoutOwners() {
        var notes = MeetingLiveNotes()
        notes.absorb(MeetingChunkNotes(topic: "Launch", summary: "s", decisions: ["Ship Monday"], nextSteps: [
            HushrelayMeetingNextStep(text: "Send the deck", owner: "Priya"),
        ]), startMs: 0, endMs: 180_000)
        notes.absorb(MeetingChunkNotes(topic: "Launch", summary: "s", decisions: ["ship monday"], nextSteps: [
            HushrelayMeetingNextStep(text: "send the deck", owner: nil),
            HushrelayMeetingNextStep(text: "Book the room", owner: nil),
        ]), startMs: 180_000, endMs: 360_000)
        XCTAssertEqual(notes.decisions, ["Ship Monday"])
        XCTAssertEqual(notes.nextSteps, [
            HushrelayMeetingNextStep(text: "Send the deck", owner: nil),
            HushrelayMeetingNextStep(text: "Book the room", owner: nil),
        ])
        XCTAssertEqual(notes.chapters.chapters.count, 1)
    }
}

@MainActor
final class MeetingLiveRunnerTests: XCTestCase {
    private var lines: [MeetingLine] = (0..<12).map { MeetingLine(startMs: $0 * 20_000, text: "we talked about the launch plan and the deck today") }

    func testAPassRunsWhenDueAndFeedsTheLiveNotes() async {
        let stub = StubNotes()
        stub.notes = { _, _ in
            MeetingChunkNotes(topic: "Launch plan", summary: "The plan.", decisions: ["Ship Monday"], nextSteps: [])
        }
        let changed = expectation(description: "notes")
        changed.assertForOverFulfill = false
        var latest = MeetingLiveNotes()
        let runner = MeetingLiveRunner(
            generator: stub, unavailableReason: nil,
            lines: { [lines] in lines }, timelineMs: { 240_000 },
            conditions: { MeetingLiveConditions(isForeground: true, thermal: .nominal, isLowPower: false) },
            changed: { notes in
                latest = notes
                if !notes.decisions.isEmpty { changed.fulfill() }
            }
        )
        runner.consider()
        await fulfillment(of: [changed], timeout: 5)
        XCTAssertEqual(latest.chapters.chapters.map(\.title), ["Launch plan"])
        XCTAssertEqual(latest.decisions, ["Ship Monday"])
        XCTAssertEqual(stub.notesCalls.count, 1)
        runner.consider()
        XCTAssertEqual(stub.notesCalls.count, 1, "the next pass waits for three more minutes")
        XCTAssertEqual(runner.stop().map(\.title), ["Launch plan"])
    }

    func testNothingRunsInTheBackgroundAndItSaysWhy() async {
        let stub = StubNotes()
        var latest = MeetingLiveNotes()
        let runner = MeetingLiveRunner(
            generator: stub, unavailableReason: nil,
            lines: { [lines] in lines }, timelineMs: { 240_000 },
            conditions: { MeetingLiveConditions(isForeground: false, thermal: .nominal, isLowPower: false) },
            changed: { latest = $0 }
        )
        runner.consider()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(stub.notesCalls.isEmpty)
        XCTAssertNotNil(latest.status)
    }

    func testWithoutAppleIntelligenceItNeverRunsAndSaysWhy() {
        let runner = MeetingLiveRunner(
            generator: nil, unavailableReason: "Turn on Apple Intelligence",
            lines: { [lines] in lines }, timelineMs: { 240_000 },
            conditions: { MeetingLiveConditions(isForeground: true, thermal: .nominal, isLowPower: false) },
            changed: { _ in }
        )
        runner.consider()
        XCTAssertEqual(runner.notes.status, "Turn on Apple Intelligence")
        XCTAssertTrue(runner.stop().isEmpty)
    }

    func testFinishKeepsTwoOrMoreLiveChapters() async throws {
        var meeting = HushrelayMeeting(id: "abc-1", start: HushrelayMeetingStart(utcMs: 1_790_000_500_000, offsetSeconds: 0), durationMs: 0)
        meeting.segments = lines.map {
            HushrelayMeetingSegment(startMs: $0.startMs, endMs: $0.startMs + 10_000, source: .room, text: $0.text, cleaned: $0.text)
        }
        let live = [
            HushrelayMeetingChapter(title: "Launch plan", startMs: 0),
            HushrelayMeetingChapter(title: "Hiring", startMs: 120_000),
        ]
        let doneOutcome = await MeetingPipeline.summarize(
            StoredMeeting(meeting: meeting, status: .queued), generator: StubNotes(), unavailableReason: nil, liveChapters: live
        )
        let done = try XCTUnwrap(doneOutcome)
        XCTAssertNotNil(done.meeting.summary)
        XCTAssertEqual(done.meeting.chapters, live)
        let noneOutcome = await MeetingPipeline.summarize(
            StoredMeeting(meeting: meeting, status: .queued), generator: nil, unavailableReason: "no", liveChapters: live
        )
        let none = try XCTUnwrap(noneOutcome)
        XCTAssertEqual(none.meeting.chapters, live, "live chapters survive a meeting with no summary")
    }
}
