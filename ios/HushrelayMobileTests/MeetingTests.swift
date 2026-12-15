import XCTest
@testable import Hushrelay

/// A stand-in for Apple's model: canned notes, and a count of every call.
final class StubNotes: MeetingNotesGenerating, @unchecked Sendable {
    private let lock = NSLock()
    private var _notesCalls: [String] = []
    private var _summaryCalls: [String] = []
    var failNotesOn: Set<Int> = []
    var unavailableOn: Set<Int> = []
    var failSummaries = false
    /// The model's context, as `AppleMeetingNotes` would work it out.
    var tokenBudget = MeetingTokenBudget(notesInput: 1_200, foldInput: 1_200)
    /// The model counts this many times the estimate (a tokenizer that cuts finer).
    var countFactor = 1
    /// Transcripts longer than this many characters overflow the model.
    var tooLongOver: Int?
    var notes: (Int, String) -> MeetingChunkNotes = { index, _ in
        MeetingChunkNotes(topic: "Topic \(index)", summary: "Part \(index) was discussed.", decisions: [], nextSteps: [])
    }
    var fold: (String) -> String = { _ in "Folded." }
    /// Speaker-attributed notes: the transcript and legend it was given in, canned notes out.
    var attributed: (String, MeetingSpeakerLegend, Int) -> MeetingAttributedNotes = { _, _, _ in
        MeetingAttributedNotes(topic: "Topic", summary: "Attributed part was discussed.", decisions: [], nextSteps: [])
    }
    private var _attributedCalls: [String] = []

    var notesCalls: [String] { lock.withLock { _notesCalls } }
    var summaryCalls: [String] { lock.withLock { _summaryCalls } }
    var attributedCalls: [String] { lock.withLock { _attributedCalls } }

    func attributedNotes(forTranscript transcript: String, legend: MeetingSpeakerLegend, lineCount: Int) async throws
        -> MeetingAttributedNotes {
        lock.withLock { _attributedCalls.append(transcript) }
        return attributed(transcript, legend, lineCount)
    }

    struct Failure: Error {}

    func budget(legend: MeetingSpeakerLegend?) async -> MeetingTokenBudget { tokenBudget }

    func tokens(in text: String) async -> Int { MeetingTokenEstimate.tokens(in: text) * countFactor }

    func notes(forTranscript transcript: String) async throws -> MeetingChunkNotes {
        if let tooLongOver, transcript.count > tooLongOver { throw MeetingModelError.tooLong }
        let index = lock.withLock { () -> Int in
            _notesCalls.append(transcript)
            return _notesCalls.count - 1
        }
        if unavailableOn.contains(index) { throw MeetingModelError.unavailable }
        if failNotesOn.contains(index) { throw Failure() }
        return notes(index, transcript)
    }

    func summary(ofNotes notes: String) async throws -> String {
        lock.withLock { _summaryCalls.append(notes) }
        if failSummaries { throw Failure() }
        return fold(notes)
    }
}

extension MeetingSummaryOutcome {
    var value: MeetingSummarization? {
        if case .summarized(let result) = self { return result }
        return nil
    }
}

final class MeetingCleanupTests: XCTestCase {
    func testALineKeepsWhatWasHeardAndGainsACleanedLine() throws {
        let heard = "So um let's review the roadmap for the, the desktop app."
        let segment = try XCTUnwrap(MeetingPipeline.segment(startMs: 0, endMs: 5000, heard: heard, language: "en-US"))
        XCTAssertEqual(segment.text, heard, "raw is what the recognizer heard")
        XCTAssertNotEqual(segment.cleaned, heard)
        XCTAssertFalse(segment.cleaned.lowercased().contains(" um "), segment.cleaned)
        XCTAssertEqual(segment.source, .room)
        XCTAssertEqual(segment.startMs, 0)
        XCTAssertEqual(segment.endMs, 5000)
    }

    func testALineOfOnlyFillersKeepsItsRawTextAndHasAnEmptyCleanedOne() throws {
        let segment = try XCTUnwrap(MeetingPipeline.segment(startMs: 0, endMs: 900, heard: "Um, uh", language: "en-US"))
        XCTAssertEqual(segment.text, "Um, uh")
        XCTAssertEqual(segment.cleaned, "")
    }

    func testNothingSaidIsNoLine() {
        XCTAssertNil(MeetingPipeline.segment(startMs: 0, endMs: 900, heard: "  ", language: nil))
        XCTAssertNil(MeetingPipeline.segment(startMs: 0, endMs: 900, heard: "...", language: nil))
    }

    func testHiddenCharactersNeverReachTheFile() throws {
        let segment = try XCTUnwrap(MeetingPipeline.segment(startMs: 0, endMs: 900, heard: "hello\u{200B} wor\u{07}ld\r\n", language: "en-US"))
        XCTAssertEqual(segment.text, "hello world")
        XCTAssertFalse(HushrelayWordsText.hasHidden(segment.cleaned, inWrite: true))
    }

    func testAnEndBeforeTheStartIsRaisedToIt() throws {
        let segment = try XCTUnwrap(MeetingPipeline.segment(startMs: 500, endMs: 100, heard: "word", language: nil))
        XCTAssertEqual(segment.endMs, 500)
    }
}

final class MeetingTurnDetectorTests: XCTestCase {
    /// A tenth of a second, about what one microphone buffer gives.
    private let tick = 1_600

    /// Speech as a recognizer meets it: 0.4 s of voice, then a 0.1 s gap between words.
    private func speak(_ detector: inout MeetingTurnDetector, seconds: Double, level: Float = 0.2) -> [MeetingTurnDetector.Step] {
        (0..<Int(seconds * 10)).map { index in detector.add(frames: tick, level: index % 5 == 4 ? 0.001 : level) }
    }

    private func quiet(_ detector: inout MeetingTurnDetector, seconds: Double, level: Float = 0.001) -> [MeetingTurnDetector.Step] {
        (0..<Int(seconds * 10)).map { _ in detector.add(frames: tick, level: level) }
    }

    func testSilenceIsNeverATurn() {
        var detector = MeetingTurnDetector()
        XCTAssertTrue(quiet(&detector, seconds: 10).allSatisfy { $0 == .outside })
    }

    func testATurnStartsWithSpeechAndEndsAtAPause() {
        var detector = MeetingTurnDetector()
        let speech = speak(&detector, seconds: 3)
        XCTAssertEqual(speech.first, .start)
        XCTAssertTrue(speech.dropFirst().allSatisfy { $0 == .inside }, "the gaps between words don't end it")
        let pause = quiet(&detector, seconds: 1)
        XCTAssertEqual(pause.filter { $0 != .inside && $0 != .outside }, [.end(trailingSilence: 8 * tick)], "0.8 s of quiet ends it")
        XCTAssertFalse(detector.inTurn)
    }

    func testAShortBreathDoesNotEndATurn() {
        var detector = MeetingTurnDetector()
        _ = speak(&detector, seconds: 2)
        _ = quiet(&detector, seconds: 0.5)
        XCTAssertTrue(speak(&detector, seconds: 2).allSatisfy { $0 == .inside })
    }

    func testALongTurnIsCutAtTheFirstGapAfterTheMaximum() {
        var detector = MeetingTurnDetector()
        let steps = speak(&detector, seconds: 35)
        let end = steps.firstIndex { if case .end = $0 { true } else { false } }
        XCTAssertEqual(end, 299, "the first gap once 30 s have run")
        XCTAssertEqual(steps[299], .end(trailingSilence: tick))
    }

    func testSpeechThatNeverPausesIsCutAtTheHardMaximum() {
        var detector = MeetingTurnDetector()
        detector.riseSeconds = .infinity
        let steps = quiet(&detector, seconds: 41, level: 0.2)
        XCTAssertEqual(steps.firstIndex { if case .end = $0 { true } else { false } }, 399)
    }

    func testASteadyHumStopsCountingAsSpeech() {
        var detector = MeetingTurnDetector()
        XCTAssertTrue(detector.isSpeech(0.03))
        _ = quiet(&detector, seconds: 120, level: 0.03)
        XCTAssertFalse(detector.isSpeech(0.03), "the room's level rose to the hum")
        XCTAssertTrue(detector.isSpeech(0.3), "a voice over it still counts")
    }
}

final class MeetingSummarizerTests: XCTestCase {
    private func lines(_ count: Int, characters: Int = 1_000) -> [MeetingLine] {
        (0..<count).map { MeetingLine(startMs: $0 * 30_000, text: String(repeating: "word ", count: characters / 5)) }
    }

    func testTooLittleSpeechIsNotSummarizedAndNeverAsksTheModel() async {
        let stub = StubNotes()
        let result = await MeetingSummarizer(generator: stub).summarize([MeetingLine(startMs: 0, text: "Hello there.")])
        XCTAssertEqual(result, .nothing)
        XCTAssertTrue(stub.notesCalls.isEmpty)
    }

    func testAShortMeetingIsOneCallAndNoChapters() async throws {
        let stub = StubNotes()
        stub.notes = { _, _ in
            MeetingChunkNotes(
                topic: "Roadmap",
                summary: "The team reviewed the roadmap.",
                decisions: ["Ship the keyboard first.", "ship the keyboard FIRST."],
                nextSteps: [
                    HushrelayMeetingNextStep(text: "Write the spec", owner: "Maya"),
                    HushrelayMeetingNextStep(text: "Book a design review", owner: "  "),
                ]
            )
        }
        let summarized = await MeetingSummarizer(generator: stub).summarize(lines(2), now: Date(timeIntervalSince1970: 1_790_000_600))
        let result = try XCTUnwrap(summarized.value)
        XCTAssertEqual(stub.notesCalls.count, 1)
        XCTAssertTrue(stub.summaryCalls.isEmpty, "one stretch needs no fold")
        XCTAssertEqual(result.summary.text, "The team reviewed the roadmap.")
        XCTAssertEqual(result.summary.decisions, ["Ship the keyboard first."])
        XCTAssertEqual(result.summary.nextSteps, [
            HushrelayMeetingNextStep(text: "Write the spec", owner: "Maya"),
            HushrelayMeetingNextStep(text: "Book a design review", owner: nil),
        ])
        XCTAssertEqual(result.summary.generatedAtMs, 1_790_000_600_000)
        XCTAssertEqual(result.summary.excerpted, false)
        XCTAssertTrue(result.chapters.isEmpty)
    }

    func testALongMeetingIsReadInStretchesThenFolded() async throws {
        let stub = StubNotes()
        stub.notes = { index, _ in
            MeetingChunkNotes(
                topic: "Topic \(index / 2)",
                summary: "Part \(index).",
                decisions: ["Decision \(index % 3)"],
                nextSteps: [HushrelayMeetingNextStep(text: "Step \(index)", owner: "Eva")]
            )
        }
        // 12 lines of about 335 tokens: three lines to a stretch of at most 1,200, so four stretches.
        let summarized = await MeetingSummarizer(generator: stub).summarize(lines(12))
        let result = try XCTUnwrap(summarized.value)
        XCTAssertEqual(stub.notesCalls.count, MeetingSummarizer.stretches(of: lines(12), maxTokens: stub.tokenBudget.notesInput).count)
        XCTAssertEqual(stub.notesCalls.count, 4)
        for call in stub.notesCalls { XCTAssertLessThanOrEqual(MeetingTokenEstimate.tokens(in: call), stub.tokenBudget.notesInput) }
        XCTAssertEqual(stub.summaryCalls.count, 1, "the stretches' summaries fit one fold")
        XCTAssertEqual(result.summary.text, "Folded.")
        XCTAssertEqual(result.summary.decisions, ["Decision 0", "Decision 1", "Decision 2"])
        XCTAssertEqual(result.summary.nextSteps.count, stub.notesCalls.count)
        XCTAssertEqual(result.summary.excerpted, false)
        XCTAssertEqual(result.chapters.map(\.title), ["Topic 0", "Topic 1"], "a topic that repeats joins the one before")
        XCTAssertEqual(result.chapters.map(\.startMs), result.chapters.map(\.startMs).sorted())
        XCTAssertEqual(Set(result.chapters.map(\.startMs)).count, result.chapters.count)
    }

    func testAVeryLongMeetingFoldsInSeveralRoundsAndEnds() async throws {
        let stub = StubNotes()
        stub.notes = { index, _ in
            MeetingChunkNotes(topic: "T\(index)", summary: String(repeating: "x", count: 900), decisions: [], nextSteps: [])
        }
        stub.fold = { _ in "Short." }
        let summarized = await MeetingSummarizer(generator: stub).summarize(lines(80))
        let result = try XCTUnwrap(summarized.value)
        XCTAssertGreaterThan(stub.summaryCalls.count, 2, "more than one round of folding")
        for call in stub.summaryCalls { XCTAssertLessThanOrEqual(MeetingTokenEstimate.tokens(in: call), stub.tokenBudget.foldInput) }
        XCTAssertEqual(result.summary.text, "Short.")
        XCTAssertEqual(result.summary.excerpted, false)
    }

    func testAStretchTheModelRefusesLeavesTheRestAndSaysExcerpted() async throws {
        let stub = StubNotes()
        stub.failNotesOn = [1]
        let summarized = await MeetingSummarizer(generator: stub).summarize(lines(12))
        let result = try XCTUnwrap(summarized.value)
        XCTAssertEqual(result.summary.excerpted, true)
        XCTAssertEqual(stub.notesCalls.count, 4, "every stretch was tried")
        XCTAssertEqual(result.chapters.map(\.title), ["Topic 0", "Topic 2", "Topic 3"], "the one it refused has no chapter")
    }

    func testAFoldThatFailsJoinsTheStretchesAndSaysExcerpted() async throws {
        let stub = StubNotes()
        stub.failSummaries = true
        let summarized = await MeetingSummarizer(generator: stub).summarize(lines(12))
        let result = try XCTUnwrap(summarized.value)
        XCTAssertEqual(result.summary.excerpted, true)
        XCTAssertTrue(result.summary.text.contains("Part 0 was discussed."))
    }

    func testEveryStretchFailingIsNoSummary() async {
        let stub = StubNotes()
        stub.failNotesOn = [0, 1, 2, 3]
        let result = await MeetingSummarizer(generator: stub).summarize(lines(12))
        XCTAssertEqual(result, .nothing)
    }

    func testStretchesKeepLinesWholeAndInOrder() {
        let all = lines(10, characters: 900)
        let stretches = MeetingSummarizer.stretches(of: all, maxTokens: 700)
        XCTAssertEqual(stretches.flatMap { $0 }, all)
        XCTAssertTrue(stretches.allSatisfy { $0.count <= 2 })
    }

    func testALineLongerThanAStretchIsCutToFit() {
        let long = [MeetingLine(startMs: 0, text: String(repeating: "a", count: 9_000))]
        let stretches = MeetingSummarizer.stretches(of: long, maxTokens: 1_000)
        XCTAssertEqual(stretches.count, 1)
        let tokens = MeetingTokenEstimate.tokens(in: stretches[0][0].text)
        XCTAssertLessThanOrEqual(tokens + 1, 1_000)
        XCTAssertGreaterThan(tokens, 990)
    }

    /// Chinese, Japanese and Korean are about a token a character: 4,000 characters would have
    /// overflowed Apple's 4,096-token context with its instructions.
    func testWritingWithoutSpacesIsCutByTokensNotCharacters() async throws {
        let stub = StubNotes()
        stub.tokenBudget = MeetingTokenBudget(notesInput: 2_400, foldInput: 2_800)
        let cjk = (0..<8).map { MeetingLine(startMs: $0 * 30_000, text: String(repeating: "会议讨论了路线图", count: 125)) }
        XCTAssertEqual(MeetingTokenEstimate.tokens(in: cjk[0].text), 1_000)
        let summarized = await MeetingSummarizer(generator: stub).summarize(cjk)
        XCTAssertNotNil(summarized.value)
        XCTAssertEqual(stub.notesCalls.count, 4, "two 1,000-token lines to a stretch")
        for call in stub.notesCalls { XCTAssertLessThanOrEqual(MeetingTokenEstimate.tokens(in: call), 2_400) }
    }

    func testAStretchTheModelSaysIsTooLongIsHalvedAndEveryLineStillRead() async throws {
        let stub = StubNotes()
        stub.tooLongOver = 1_500
        let summarized = await MeetingSummarizer(generator: stub).summarize(lines(6))
        let result = try XCTUnwrap(summarized.value)
        XCTAssertEqual(stub.notesCalls.count, 6, "each 3,000-character stretch read again a line at a time")
        XCTAssertEqual(result.summary.excerpted, false, "nothing was left out")
    }

    func testAStretchOverTheModelsOwnCountIsSplitBeforeTheModelSeesIt() async throws {
        let stub = StubNotes()
        stub.countFactor = 2
        let summarized = await MeetingSummarizer(generator: stub).summarize(lines(6))
        XCTAssertNotNil(summarized.value)
        for call in stub.notesCalls {
            XCTAssertLessThanOrEqual(MeetingTokenEstimate.tokens(in: call) * 2, stub.tokenBudget.notesInput)
        }
        XCTAssertEqual(stub.notesCalls.count, 6)
    }

    func testAModelThatCantAnswerNowLeavesTheSummaryForLater() async {
        let stub = StubNotes()
        stub.unavailableOn = [1]
        let result = await MeetingSummarizer(generator: stub).summarize(lines(12))
        XCTAssertEqual(result, .deferred)
    }

    func testABookmarkedLineReachesTheModelStarred() async throws {
        let stub = StubNotes()
        var all = lines(2)
        all[1].bookmarked = true
        _ = await MeetingSummarizer(generator: stub).summarize(all)
        let call = try XCTUnwrap(stub.notesCalls.first)
        XCTAssertFalse(call.hasPrefix("★"))
        XCTAssertTrue(call.contains("\n★ word"))
    }

    func testThePromptNamesTheLanguageAndTheInvitees() {
        XCTAssertEqual(MeetingPrompt.languageLine(for: "ja-JP"), "Write in Japanese.")
        XCTAssertEqual(MeetingPrompt.languageLine(for: "zh-Hans-CN"), "Write in Chinese.")
        XCTAssertEqual(MeetingPrompt.languageLine(for: nil), "Write in the language the transcript is in.")
        XCTAssertNil(MeetingPrompt.peopleLine([]))
        XCTAssertTrue(MeetingPrompt.peopleLine(["Priya", "Sam"])?.contains("Priya, Sam") ?? false)
    }
}

final class MeetingFinishTests: XCTestCase {
    private func recorded(segments: [(Int, Int, String)]) -> StoredMeeting {
        var meeting = HushrelayMeeting(
            id: "4f6c1e2a-8d3b-4c55-9a1e-2b7f0c9d1e11",
            start: HushrelayMeetingStart(utcMs: 1_790_000_500_000, offsetSeconds: 3_600, timeZone: "Europe/Oslo"),
            durationMs: 0
        )
        meeting.title = "Roadmap review"
        meeting.device = HushrelayMeetingDevice(kind: .iphone, model: "iPhone17,1", os: "iOS 26.1")
        meeting.segments = segments.compactMap {
            MeetingPipeline.segment(startMs: $0.0, endMs: $0.1, heard: $0.2, language: "en-US")
        }
        return StoredMeeting(meeting: meeting, status: .processing)
    }

    /// Stop, then the summary: what the controller does when Hushrelay is in front.
    private func finish(
        _ stored: StoredMeeting, durationMs: Int?, generator: (any MeetingNotesGenerating)?, unavailableReason: String?
    ) async -> StoredMeeting {
        let ended = MeetingPipeline.endTranscript(stored, durationMs: durationMs)
        XCTAssertEqual(ended.status, .queued, "the transcript is saved before the summary is written")
        guard let done = await MeetingPipeline.summarize(ended, generator: generator, unavailableReason: unavailableReason) else {
            XCTFail("the summary was deferred")
            return ended
        }
        return done
    }

    func testASummaryTheModelCantWriteNowLeavesTheMeetingQueuedAsItWas() async {
        let stub = StubNotes()
        stub.unavailableOn = [0]
        let ended = MeetingPipeline.endTranscript(recorded(segments: speech), durationMs: 65_000)
        let done = await MeetingPipeline.summarize(ended, generator: stub, unavailableReason: nil)
        XCTAssertNil(done, "nothing to save: the meeting stays queued")
        XCTAssertEqual(ended.status, .queued)
    }

    func testABookmarkStarsTheLineThatHadBegunByThen() {
        var stored = recorded(segments: speech)
        stored.moments = [MeetingMoment(atMs: 7_000)]
        XCTAssertEqual(MeetingPipeline.lines(of: stored).map(\.bookmarked), [false, true])
        stored.moments = [MeetingMoment(atMs: 2_000)]
        XCTAssertEqual(MeetingPipeline.lines(of: stored).map(\.bookmarked), [true, false])
    }

    private let speech = [
        (0, 5_000, "So um let's review the roadmap for the, the desktop app and the order of the work that comes next."),
        (5_500, 12_000, "Okay we agreed to ship the keyboard first, uh then the onboarding flow."),
    ]

    func testWithoutAppleIntelligenceTheMeetingIsATranscriptAndSaysWhy() async {
        let done = await finish(
            recorded(segments: speech), durationMs: 65_000, generator: nil, unavailableReason: "Turn on Apple Intelligence in Settings"
        )
        XCTAssertEqual(done.status, .complete)
        XCTAssertNil(done.meeting.summary)
        XCTAssertEqual(done.meeting.summarizer, HushrelayMeetingSummarizer(engine: .none))
        XCTAssertEqual(done.meeting.cleanup, .rules)
        XCTAssertEqual(done.meeting.durationMs, 65_000)
        XCTAssertEqual(done.summaryNote, "Turn on Apple Intelligence in Settings")
        XCTAssertEqual(done.meeting.segments.count, 2, "the transcript is whole")
    }

    func testTheDurationNeverEndsBeforeTheLastLine() async {
        let done = await finish(recorded(segments: speech), durationMs: 3_000, generator: nil, unavailableReason: nil)
        XCTAssertEqual(done.meeting.durationMs, 12_000)
    }

    func testWithTheModelTheMeetingGainsASummaryAndNamesTheSummarizer() async {
        let stub = StubNotes()
        stub.notes = { _, _ in
            MeetingChunkNotes(
                topic: "Roadmap", summary: "The team agreed to ship the keyboard first.",
                decisions: ["Ship the keyboard first."], nextSteps: [HushrelayMeetingNextStep(text: "Write the spec", owner: "Maya")]
            )
        }
        let done = await finish(recorded(segments: speech), durationMs: 65_000, generator: stub, unavailableReason: nil)
        XCTAssertEqual(done.meeting.summarizer.engine, .appleFoundationModels)
        XCTAssertEqual(done.meeting.summary?.decisions, ["Ship the keyboard first."])
        XCTAssertNil(done.summaryNote)
        XCTAssertEqual(stub.notesCalls.count, 1)
        XCTAssertTrue(stub.notesCalls[0].contains("Let's review") || stub.notesCalls[0].contains("let's review"), "the model reads the cleaned lines")
        XCTAssertFalse(stub.notesCalls[0].contains(" um "), "…not the fillers")
    }

    func testTheFileAMeetingExportsReadsBackWithNothingSkipped() async throws {
        let stub = StubNotes()
        stub.notes = { _, _ in
            MeetingChunkNotes(topic: "Roadmap", summary: "The team reviewed the roadmap.", decisions: ["Ship it."], nextSteps: [HushrelayMeetingNextStep(text: "Write the spec", owner: nil)])
        }
        let done = await finish(recorded(segments: speech), durationMs: 65_000, generator: stub, unavailableReason: nil)
        let prepared = try MeetingExport.prepare(done)
        defer { MeetingExport.discard(prepared) }
        XCTAssertEqual(prepared.notExported, [])
        XCTAssertTrue(prepared.url.lastPathComponent.hasPrefix("hushrelay-meeting-20260921-1421"), prepared.url.lastPathComponent)
        XCTAssertEqual(prepared.url.pathExtension, "hushrelaymeeting")
        guard case .read(let file) = HushrelayMeetingReader.read(try Data(contentsOf: prepared.url)) else { return XCTFail("refused") }
        XCTAssertEqual(file.skipped, [])
        XCTAssertEqual(file.meeting.segments, done.meeting.segments)
        XCTAssertEqual(file.meeting.summary, done.meeting.summary)
        XCTAssertEqual(file.meeting.start, done.meeting.start)
        XCTAssertEqual(file.meeting.summarizer.engine, .appleFoundationModels)
        XCTAssertEqual(file.madeBy.app, "Hushrelay for iPhone")
        XCTAssertNil(String(data: try Data(contentsOf: prepared.url), encoding: .utf8)?.range(of: "audio"))
        MeetingExport.discard(prepared)
        XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.url.path))
    }

    func testATranscriptOnlyMeetingExportsWithoutASummary() async throws {
        let done = await finish(recorded(segments: speech), durationMs: 65_000, generator: nil, unavailableReason: nil)
        let output = try HushrelayMeetingWriter.write(done.meeting, appVersion: "1.0.0")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: output.data) as? [String: Any])
        XCTAssertNil(json["summary"])
        XCTAssertEqual((json["summarizer"] as? [String: Any])?["engine"] as? String, "none")
        XCTAssertEqual((json["cleanup"] as? [String: Any])?["method"] as? String, "rules")
        XCTAssertEqual(output.notExported, [])
    }
}

final class MeetingWriterRulesTests: XCTestCase {
    private func meeting() -> HushrelayMeeting {
        var meeting = HushrelayMeeting(
            id: "abc-1", start: HushrelayMeetingStart(utcMs: 1_790_000_500_000, offsetSeconds: 0), durationMs: 10_000
        )
        meeting.summarizer = HushrelayMeetingSummarizer(engine: .appleFoundationModels)
        return meeting
    }

    private func segment(_ start: Int, _ text: String, cleaned: String? = nil) -> HushrelayMeetingSegment {
        HushrelayMeetingSegment(startMs: start, endMs: start + 10, source: .room, text: text, cleaned: cleaned ?? text)
    }

    func testEntriesAReaderWouldSkipAreLeftOutWithTheirReasons() throws {
        var m = meeting()
        m.segments = [
            segment(0, "fine"),
            segment(20, "bad\u{0007}control"),
            segment(40, "..."),
            segment(60, "fine again", cleaned: "x\u{200B}y"),
            segment(0, "fine"),
            HushrelayMeetingSegment(startMs: 100, endMs: 50, source: .room, text: "backwards", cleaned: "backwards"),
        ]
        m.summary = HushrelayMeetingSummary(
            text: "Summary.", decisions: ["Ship it.", "ship IT.", "..."],
            nextSteps: [HushrelayMeetingNextStep(text: "Do it", owner: nil), HushrelayMeetingNextStep(text: "do IT", owner: nil)]
        )
        let output = try HushrelayMeetingWriter.write(m, appVersion: "1.0.0")
        XCTAssertEqual(Set(output.notExported), [
            HushrelayMeetingSkip(path: "segments[1]", reason: .hiddenCharacters),
            HushrelayMeetingSkip(path: "segments[2]", reason: .noLetters),
            HushrelayMeetingSkip(path: "segments[3]", reason: .hiddenCharacters),
            HushrelayMeetingSkip(path: "segments[4]", reason: .duplicate),
            HushrelayMeetingSkip(path: "segments[5]", reason: .badTiming),
            HushrelayMeetingSkip(path: "summary.decisions[1]", reason: .duplicate),
            HushrelayMeetingSkip(path: "summary.decisions[2]", reason: .noLetters),
            HushrelayMeetingSkip(path: "summary.nextSteps[1]", reason: .duplicate),
        ])
        guard case .read(let file) = HushrelayMeetingReader.read(output.data) else { return XCTFail("refused") }
        XCTAssertEqual(file.skipped, [], "the writer's own reader skips nothing in it")
        XCTAssertEqual(file.meeting.segments.count, 1)
    }

    func testASummaryNeedsAnEngine() throws {
        var m = meeting()
        m.summarizer = HushrelayMeetingSummarizer(engine: .none)
        m.summary = HushrelayMeetingSummary(text: "Summary.")
        let output = try HushrelayMeetingWriter.write(m, appVersion: "1.0.0")
        XCTAssertNil(output.meeting.summary)
    }

    func testAMeetingNoReaderCouldPlaceIsNotWritten() {
        var m = meeting()
        m.id = "../escape"
        XCTAssertThrowsError(try HushrelayMeetingWriter.write(m, appVersion: "1"))
        m = meeting()
        m.durationMs = 172_800_001
        XCTAssertThrowsError(try HushrelayMeetingWriter.write(m, appVersion: "1"))
    }

    func testATitleOfNoLettersFallsBackToMeeting() throws {
        var m = meeting()
        m.title = "..."
        XCTAssertEqual(try HushrelayMeetingWriter.write(m, appVersion: "1").meeting.title, "Meeting")
    }

    func testTheFileIsAtMostTheLimitsAllowAndSegmentsPastTheListLimitAreLeftOut() throws {
        var m = meeting()
        m.segments = (0..<10_005).map { segment($0 * 10, "word") }
        let output = try HushrelayMeetingWriter.write(m, appVersion: "1")
        XCTAssertEqual(output.meeting.segments.count, 10_000)
        XCTAssertEqual(output.notExported.count, 5)
        XCTAssertTrue(output.notExported.allSatisfy { $0.reason == .overLimit })
    }

    func testTheWriterAndTheSchemaAgree() throws {
        var m = meeting()
        m.title = "Roadmap review"
        m.device = HushrelayMeetingDevice(kind: .iphone, model: "iPhone17,1", os: "iOS 26.1")
        m.segments = [segment(0, "So um hello.", cleaned: "So hello.")]
        m.summary = HushrelayMeetingSummary(
            text: "Hello.", decisions: ["Ship it."], nextSteps: [HushrelayMeetingNextStep(text: "Write", owner: "Maya")],
            generatedAtMs: 1_790_000_600_000, excerpted: false
        )
        m.chapters = [HushrelayMeetingChapter(title: "Hello", summary: "", startMs: 0)]
        let output = try HushrelayMeetingWriter.write(m, appVersion: "1.2.3")
        let folder = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "hushrelay-meeting", withExtension: nil))
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("hushrelay-meeting.schema.json"))) as? NSDictionary)
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: output.data) as? NSDictionary)
        XCTAssertEqual(SchemaCheck(root: schema).errors(in: parsed), [])
    }
}

final class MeetingStoreTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingStoreTests-" + UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func stored(_ id: String, start: Int, status: StoredMeeting.Status = .complete) -> StoredMeeting {
        StoredMeeting(
            meeting: HushrelayMeeting(id: id, start: HushrelayMeetingStart(utcMs: start, offsetSeconds: 0), durationMs: 1_000),
            status: status
        )
    }

    func testMeetingsAreKeptNewestFirstAndCanBeDeleted() throws {
        let store = MeetingStore(folder: folder)
        try store.save(stored("older", start: 1_000))
        try store.save(stored("newer", start: 2_000))
        XCTAssertEqual(store.all().map(\.id), ["newer", "older"])
        store.delete(id: "older")
        XCTAssertEqual(store.all().map(\.id), ["newer"])
    }

    func testTheWholeMeetingComesBackAsItWasSaved() throws {
        let store = MeetingStore(folder: folder)
        var original = stored("full", start: 1_790_000_500_000)
        original.meeting.segments = [HushrelayMeetingSegment(startMs: 0, endMs: 5, source: .room, text: "um hi", cleaned: "Hi.")]
        original.meeting.summary = HushrelayMeetingSummary(text: "Hi.", decisions: ["a"], nextSteps: [HushrelayMeetingNextStep(text: "b", owner: "c")])
        original.meeting.summarizer = HushrelayMeetingSummarizer(engine: .appleFoundationModels)
        original.summaryNote = "note"
        try store.save(original)
        XCTAssertEqual(store.all(), [original])
    }

    func testAMeetingSavedBeforeBookmarksAndCalendarStillReads() throws {
        let store = MeetingStore(folder: folder)
        var original = stored("older-build", start: 1_000)
        original.moments = [MeetingMoment(atMs: 5)]
        original.people = ["Priya"]
        original.language = "en-US"
        try store.save(original)
        let url = folder.appendingPathComponent("older-build.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        for key in ["moments", "people", "imported", "language"] { json.removeValue(forKey: key) }
        var meeting = try XCTUnwrap(json["meeting"] as? [String: Any])
        for key in ["moments", "tags", "templateName"] { meeting.removeValue(forKey: key) }
        json["meeting"] = meeting
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let read = try XCTUnwrap(store.all().first)
        original.moments = []
        XCTAssertEqual(read.meeting, original.meeting)
        XCTAssertEqual(read.moments, [])
        XCTAssertEqual(read.people, [])
        XCTAssertFalse(read.imported)
        XCTAssertNil(read.language)
    }

    /// Bookmarks saved beside the meeting, before version 2 of the file gave them a place in it, move in.
    func testBookmarksSavedBesideTheMeetingMoveIntoIt() throws {
        let store = MeetingStore(folder: folder)
        try store.save(stored("before-v2", start: 1_000))
        let url = folder.appendingPathComponent("before-v2.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["moments"] = [["atMs": 5], ["atMs": 9]]
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let read = try XCTUnwrap(store.all().first)
        XCTAssertEqual(read.meeting.moments, [MeetingMoment(atMs: 5), MeetingMoment(atMs: 9)])
        XCTAssertEqual(read.meeting.moments.first?.kind, .bookmark)
    }

    func testAnIdThatIsNotAnIdNeverNamesAFile() {
        let store = MeetingStore(folder: folder)
        XCTAssertThrowsError(try store.save(stored("../../escape", start: 1)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().appendingPathComponent("escape.json").path))
    }

    func testAMeetingCutShortKeepsItsLinesAndIsMarkedSo() throws {
        let store = MeetingStore(folder: folder)
        try store.save(stored("rec", start: 1, status: .recording))
        try store.save(stored("proc", start: 2, status: .processing))
        try store.save(stored("done", start: 3, status: .complete))
        try store.save(stored("queued", start: 4, status: .queued))
        store.recoverInterrupted()
        let statuses = Dictionary(uniqueKeysWithValues: store.all().map { ($0.id, $0.status) })
        XCTAssertEqual(statuses, ["rec": .interrupted, "proc": .interrupted, "done": .complete, "queued": .queued],
                       "a summary still to write survives a restart")
    }

    func testAnUnreadableFileIsLeftAlone() throws {
        let store = MeetingStore(folder: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let junk = folder.appendingPathComponent("junk.json")
        try Data("not json".utf8).write(to: junk)
        XCTAssertTrue(store.all().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: junk.path))
    }
}

final class MeetingSettingsAndAvailabilityTests: XCTestCase {
    func testMeetingsAreOnByDefaultAndTheSwitchSticks() throws {
        let suite = "meetings-settings-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let settings = MeetingsSettings(suite: suite)
        XCTAssertTrue(settings.isEnabled)
        settings.isEnabled = false
        XCTAssertFalse(MeetingsSettings(suite: suite).isEnabled)
    }

    func testWithoutAppleIntelligenceThereIsNoSummarizerAndAReason() {
        for availability in [AppleIntelligenceCleanupAvailability.deviceNotEligible, .appleIntelligenceOff, .requiresIOS26, .modelNotReady] {
            XCTAssertNotNil(MeetingSummaryAvailability.unavailableReason(availability: availability, language: "en-US"), "\(availability)")
        }
    }

    func testTheTitleNamesTheStartInTheZoneItWasRecordedIn() {
        let start = HushrelayMeetingStart(utcMs: 1_790_000_500_000, offsetSeconds: 3_600)
        let title = MeetingTitle.make(start: start, locale: Locale(identifier: "en_US"))
        XCTAssertTrue(title.contains("2026"), title)
        XCTAssertTrue(title.contains("3:21") || title.contains("15:21"), title)
    }

    func testTheDeviceIsTheHardwareModelNeverTheNameOfTheIPhone() {
        let device = MeetingDevice.current()
        XCTAssertEqual(device.kind, .iphone)
        XCTAssertNotNil(device.model)
        XCTAssertTrue(device.os?.hasPrefix("iOS ") ?? false)
    }
}

import AVFAudio

/// The recorder's writer with synthetic audio: no microphone is needed to check where turns
/// start and end, what format they are in, and that silence never reaches the speech model.
final class MeetingTurnWriterTests: XCTestCase {
    private var folder: URL!
    private var turns: [MeetingRecorder.Turn] = []
    private let lock = NSLock()

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingTurnWriterTests-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        turns = []
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func writer() -> MeetingTurnWriter {
        MeetingTurnWriter(folder: folder, clock: MeetingSharedClock(startedAt: Date())) { [self] turn in lock.withLock { turns.append(turn) } }
    }

    /// `seconds` of a 440 Hz tone at `amplitude`, as the 48 kHz buffers a microphone gives, 4,096
    /// frames each, speech-like: the last 0.2 s of every half second is a gap between words, longer
    /// than one buffer so the writer always sees it.
    private func feed(_ writer: MeetingTurnWriter, seconds: Double, amplitude: Float) throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        var remaining = Int(seconds * 48_000)
        var phase = 0
        while remaining > 0 {
            let frames = min(4_096, remaining)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            let samples = try XCTUnwrap(buffer.floatChannelData?[0])
            for index in 0..<frames {
                let inGap = (phase + index) % 24_000 >= 14_400
                samples[index] = (inGap ? 0.0001 : amplitude) * sin(2 * .pi * 440 * Float(phase + index) / 48_000)
            }
            phase += frames
            remaining -= frames
            writer.process(buffer)
        }
    }

    func testTwoStretchesOfSpeechAreTwoTimedTurnsAndTheSilenceIsNotKept() throws {
        let writer = writer()
        try feed(writer, seconds: 5, amplitude: 0.5)
        try feed(writer, seconds: 3, amplitude: 0.0001)
        try feed(writer, seconds: 4, amplitude: 0.5)
        writer.finish()
        let all = lock.withLock { turns }
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(Double(all[0].startMs), 0, accuracy: 100)
        XCTAssertEqual(Double(all[0].endMs), 5_040, accuracy: 150, "the last word and a short tail")
        XCTAssertEqual(Double(all[1].startMs), 7_650, accuracy: 150, "the next speech, less a short pre-roll")
        XCTAssertEqual(Double(all[1].endMs), 12_000, accuracy: 150)
        for turn in all {
            let file = try AVAudioFile(forReading: turn.url)
            XCTAssertEqual(file.fileFormat.sampleRate, 16_000)
            XCTAssertEqual(file.fileFormat.channelCount, 1)
            XCTAssertLessThan(Double(file.length) / 16_000, 6.2, "never the 3 s of silence")
        }
    }

    func testALongTurnIsCutAtAGapAfterTheMaximumAndTheRestIsFlushed() throws {
        let writer = writer()
        try feed(writer, seconds: 95, amplitude: 0.5)
        writer.finish()
        let all = lock.withLock { turns }
        XCTAssertEqual(all.count, 4, "three of about 30 s, and what is left")
        for turn in all {
            let seconds = Double(try AVAudioFile(forReading: turn.url).length) / 16_000
            XCTAssertEqual(Double(turn.endMs - turn.startMs) / 1000, seconds, accuracy: 0.05)
            XCTAssertLessThanOrEqual(seconds, 31)
        }
        XCTAssertEqual(all.map(\.startMs), all.map(\.startMs).sorted())
    }

    func testSilenceNeverBecomesATurn() throws {
        let writer = writer()
        try feed(writer, seconds: 30, amplitude: 0.0001)
        writer.finish()
        XCTAssertTrue(lock.withLock { turns }.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [], "and no file is left")
    }

    func testASoundTooShortToBeSpeechIsNotKept() throws {
        let writer = writer()
        try feed(writer, seconds: 0.3, amplitude: 0.5)
        writer.finish()
        XCTAssertTrue(lock.withLock { turns }.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testAnInterruptionEndsTheTurnWhereItStands() throws {
        let writer = writer()
        try feed(writer, seconds: 12, amplitude: 0.5)
        writer.endTurn()
        try feed(writer, seconds: 12, amplitude: 0.5)
        writer.finish()
        let all = lock.withLock { turns }
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(Double(all[0].endMs - all[0].startMs) / 1000, 12, accuracy: 0.1)
    }

    /// TestFlight build 1 trapped here (`_dispatch_assert_queue_fail` in the tap closure) the moment
    /// Record was pressed: the tap runs on the audio thread and must not be main-actor isolated.
    /// Needs a microphone, so the simulator on a Mac with one, with Hushrelay allowed to use it.
    @MainActor
    func testTheMicrophoneTapRunsOnTheAudioThreadWithoutTrapping() async throws {
        try XCTSkipUnless(AVAudioApplication.shared.recordPermission == .granted, "the microphone isn't allowed")
        let recorder = MeetingRecorder()
        do {
            try recorder.start(folder: folder, clock: MeetingSharedClock(startedAt: Date())) { _ in }
        } catch {
            throw XCTSkip("no microphone: \(error)")
        }
        defer { recorder.stop() }
        // 4,096 frames at 48 kHz is under 0.1 s: a second is about ten buffers on the audio thread.
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(recorder.isRunning)
    }

    func testTheBuiltInMicrophoneIsPreferredOverAnyOther() {
        XCTAssertEqual(MeetingInput.preferredIndex([.headsetMic, .builtInMic, .usbAudio]), 1)
        XCTAssertNil(MeetingInput.preferredIndex([.usbAudio]), "no built-in microphone: the system's choice")
    }
}
