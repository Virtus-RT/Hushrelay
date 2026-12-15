import AVFAudio
import XCTest
@testable import Hushrelay

final class MeetingPauseStateTests: XCTestCase {
    private func run(_ events: [MeetingPauseState.Event]) -> (MeetingPauseState, [MeetingPauseState.Effect]) {
        var state = MeetingPauseState()
        let effects = events.map { state.apply($0) }
        return (state, effects)
    }

    func testPauseStopsTheMicrophoneAndResumeStartsIt() {
        let (state, effects) = run([.pause, .resume])
        XCTAssertEqual(effects, [.stopMicrophone, .startMicrophone])
        XCTAssertFalse(state.isPaused)
    }

    func testASecondPauseOrAResumeWhileRecordingDoesNothing() {
        XCTAssertEqual(run([.resume]).1, [.none])
        XCTAssertEqual(run([.pause, .pause]).1, [.stopMicrophone, .none])
    }

    func testACallPausesAndItsEndResumes() {
        let (state, effects) = run([.interruptionBegan, .interruptionEnded(shouldResume: true)])
        XCTAssertEqual(effects, [.stopMicrophone, .startMicrophone])
        XCTAssertFalse(state.isPaused)
    }

    func testACallThatEndsWithoutSayingResumeLeavesItPausedUntilResumeByHand() {
        let (state, effects) = run([.interruptionBegan, .interruptionEnded(shouldResume: false)])
        XCTAssertEqual(effects, [.stopMicrophone, .none])
        XCTAssertTrue(state.isPaused)
        XCTAssertTrue(state.interrupted)
        var resumed = state
        XCTAssertEqual(resumed.apply(.resume), .startMicrophone)
        XCTAssertFalse(resumed.isPaused)
    }

    func testAPauseByHandOutlastsACall() {
        let (state, effects) = run([.pause, .interruptionBegan, .interruptionEnded(shouldResume: true)])
        XCTAssertEqual(effects, [.stopMicrophone, .none, .none], "the call's end never starts the microphone")
        XCTAssertTrue(state.byHand)
        XCTAssertFalse(state.interrupted)
    }

    func testPausingDuringACallKeepsItPausedAfterTheCall() {
        let (state, effects) = run([.interruptionBegan, .pause, .interruptionEnded(shouldResume: true)])
        XCTAssertEqual(effects, [.stopMicrophone, .none, .none])
        XCTAssertTrue(state.isPaused)
    }

    func testResumeDuringACallThatStillHasTheMicrophoneWaitsForTheCall() {
        let (state, effects) = run([.pause, .interruptionBegan, .resume, .resumeFailed])
        XCTAssertEqual(effects, [.stopMicrophone, .none, .startMicrophone, .none])
        XCTAssertFalse(state.byHand)
        XCTAssertTrue(state.interrupted)
        var afterCall = state
        XCTAssertEqual(afterCall.apply(.interruptionEnded(shouldResume: true)), .startMicrophone)
        XCTAssertFalse(afterCall.isPaused)
    }

    func testAnInterruptionEndWithoutABeginningIsIgnored() {
        XCTAssertEqual(run([.interruptionEnded(shouldResume: true)]).1, [.none])
    }

    func testStopStartsTheNextMeetingUnpaused() {
        XCTAssertEqual(MeetingPauseState(), MeetingPauseState(), "Stop puts back a fresh state")
        XCTAssertFalse(MeetingPauseState().isPaused)
    }
}

final class MeetingRecorderPauseTests: XCTestCase {
    /// Resume installs the microphone tap again, so it must stay off the main actor as Record's does
    /// (`MeetingTurnWriterTests.testTheMicrophoneTapRunsOnTheAudioThreadWithoutTrapping`).
    @MainActor
    func testPauseStopsListeningAndResumeListensAgainWithoutTrapping() async throws {
        try XCTSkipUnless(AVAudioApplication.shared.recordPermission == .granted, "the microphone isn't allowed")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingRecorderPauseTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let recorder = MeetingRecorder()
        do {
            try recorder.start(folder: folder, clock: MeetingSharedClock(startedAt: Date())) { _ in }
        } catch {
            throw XCTSkip("no microphone: \(error)")
        }
        defer { recorder.stop() }
        try await Task.sleep(for: .seconds(0.5))
        recorder.pause(releasingSession: true)
        XCTAssertFalse(recorder.isListening)
        XCTAssertTrue(recorder.isRunning, "a paused meeting is still being recorded")
        try recorder.resume()
        try await Task.sleep(for: .seconds(0.5))
        XCTAssertTrue(recorder.isListening)
    }
}

final class MeetingClockTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    func testTheClockCountsOnlyRecordedTime() {
        var clock = MeetingClock(startedAt: start)
        clock.pause(at: start.addingTimeInterval(60))
        XCTAssertEqual(clock.elapsed(at: start.addingTimeInterval(600)), 60, "it stands still while paused")
        clock.resume(at: start.addingTimeInterval(600))
        XCTAssertEqual(clock.elapsed(at: start.addingTimeInterval(630)), 90)
        XCTAssertEqual(clock.countsFrom, start.addingTimeInterval(540), "a running timer counts from the start plus the pause")
        XCTAssertEqual(clock.elapsedMs(at: start.addingTimeInterval(630)), 90_000)
    }

    func testPausesAddUpAndRepeatsAreIgnored() {
        var clock = MeetingClock(startedAt: start)
        clock.pause(at: start.addingTimeInterval(10))
        clock.pause(at: start.addingTimeInterval(20))
        clock.resume(at: start.addingTimeInterval(30))
        clock.resume(at: start.addingTimeInterval(40))
        clock.pause(at: start.addingTimeInterval(50))
        clock.resume(at: start.addingTimeInterval(70))
        XCTAssertEqual(clock.pausedTotal, 40)
        XCTAssertEqual(clock.elapsed(at: start.addingTimeInterval(100)), 60)
    }

    func testTheClockNeverRunsBackwards() {
        var clock = MeetingClock(startedAt: start)
        XCTAssertEqual(clock.elapsed(at: start.addingTimeInterval(-5)), 0)
        clock.pause(at: start.addingTimeInterval(10))
        clock.resume(at: start.addingTimeInterval(5))
        XCTAssertEqual(clock.pausedTotal, 0)
    }

    func testTheTurnWriterTimesTurnsFromTheSharedClock() throws {
        let clock = MeetingSharedClock(startedAt: Date().addingTimeInterval(-120))
        clock.pause(at: Date().addingTimeInterval(-100))
        clock.resume(at: Date().addingTimeInterval(-10))
        XCTAssertEqual(Double(clock.elapsedMs()), 30_000, accuracy: 200, "two minutes less a 90 s pause")
    }
}

final class MeetingWidgetTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000)
    private var labs: MeetingLabs!
    private var suite: String!

    override func setUp() {
        suite = "MeetingWidgetTests-" + UUID().uuidString
        labs = MeetingLabs(suite: suite)
    }

    override func tearDown() {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    private func meeting(_ status: StoredMeeting.Status, title: String, utcMs: Int) -> StoredMeeting {
        var meeting = HushrelayMeeting(id: UUID().uuidString.lowercased(), start: HushrelayMeetingStart(utcMs: utcMs, offsetSeconds: 0, timeZone: "UTC"), durationMs: 1_920_000)
        meeting.title = title
        return StoredMeeting(meeting: meeting, status: status)
    }

    func testWithTheLabOffNothingAboutAMeetingIsWritten() {
        let snapshot = MeetingWidgetSync.snapshot(
            labs: labs, isRecording: true, clock: MeetingClock(startedAt: now),
            meetings: [meeting(.complete, title: "Budget", utcMs: 1)], now: now
        )
        XCTAssertEqual(snapshot, .off)
        XCTAssertNil(snapshot.last)
    }

    func testTheLastMeetingSkipsTheOneBeingRecorded() {
        labs.widget = true
        let snapshot = MeetingWidgetSync.snapshot(
            labs: labs, isRecording: false, clock: nil,
            meetings: [meeting(.recording, title: "Now", utcMs: 2), meeting(.queued, title: "Budget", utcMs: 1)], now: now
        )
        XCTAssertEqual(snapshot.last?.title, "Budget")
        XCTAssertEqual(snapshot.last?.status, .summaryToWrite)
        XCTAssertEqual(snapshot.last?.durationMs, 1_920_000)
        XCTAssertFalse(snapshot.titleOnLockScreen, "the Lock Screen shows no title until the person turns it on")
        XCTAssertEqual(snapshot.recording, .idle)
    }

    func testARecordingOrPausedMeetingCarriesItsTimer() {
        labs.widget = true
        labs.widgetTitleOnLockScreen = true
        var clock = MeetingClock(startedAt: now.addingTimeInterval(-300))
        let recording = MeetingWidgetSync.snapshot(labs: labs, isRecording: true, clock: clock, meetings: [], now: now)
        XCTAssertEqual(recording.recording, .recording(countsFrom: now.addingTimeInterval(-300), startedAt: now.addingTimeInterval(-300)))
        XCTAssertTrue(recording.titleOnLockScreen)
        clock.pause(at: now.addingTimeInterval(-60))
        let paused = MeetingWidgetSync.snapshot(labs: labs, isRecording: true, clock: clock, meetings: [], now: now)
        XCTAssertEqual(paused.recording, .paused(elapsed: 240, startedAt: now.addingTimeInterval(-300)))
    }

    func testAnIdleWidgetIsOneEntry() {
        let snapshot = HushrelayMeetingWidgetSnapshot(isOn: true)
        XCTAssertEqual(HushrelayMeetingWidgetTimeline.entries(snapshot, now: now), [HushrelayMeetingWidgetEntry(date: now, snapshot: snapshot)])
    }

    @MainActor
    func testARecordingWidgetFallsBackToRecordWhenTheMeetingMustHaveEnded() {
        let started = now.addingTimeInterval(-3_600)
        var snapshot = HushrelayMeetingWidgetSnapshot(isOn: true)
        snapshot.recording = .recording(countsFrom: started, startedAt: started)
        let entries = HushrelayMeetingWidgetTimeline.entries(snapshot, now: now)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0], HushrelayMeetingWidgetEntry(date: now, snapshot: snapshot))
        XCTAssertEqual(entries[1].date, started.addingTimeInterval(HushrelayMeetingWidgetTimeline.maxDuration))
        XCTAssertEqual(entries[1].snapshot.recording, .idle)
        XCTAssertEqual(HushrelayMeetingWidgetTimeline.maxDuration, MeetingController.maxDuration)
    }

    func testAStaleRecordingSnapshotIsShownAsIdle() {
        var snapshot = HushrelayMeetingWidgetSnapshot(isOn: true)
        snapshot.recording = .paused(elapsed: 10, startedAt: now.addingTimeInterval(-7 * 3_600))
        let entries = HushrelayMeetingWidgetTimeline.entries(snapshot, now: now)
        XCTAssertEqual(entries.map(\.snapshot.recording), [.idle])
    }

    func testTheSnapshotRoundTripsThroughTheStoreAndUnchangedWritesAreSkipped() {
        let store = HushrelayMeetingWidgetStore(suite: suite)
        XCTAssertEqual(store.read(), .off, "nothing written reads as off")
        var snapshot = HushrelayMeetingWidgetSnapshot(isOn: true)
        snapshot.last = .init(title: "Budget", start: now, durationMs: 5, status: .cutShort)
        XCTAssertTrue(store.write(snapshot))
        XCTAssertEqual(store.read(), snapshot)
        XCTAssertFalse(store.write(snapshot))
    }
}

final class MeetingLiveTranscriptStatusTests: XCTestCase {
    func testTheCardSaysWhenItIsBehind() {
        XCTAssertEqual(MeetingLiveTranscriptStatus(waitingTurns: 0, isPaused: false), .listening)
        XCTAssertEqual(MeetingLiveTranscriptStatus(waitingTurns: 0, isPaused: true), .paused)
        XCTAssertEqual(MeetingLiveTranscriptStatus(waitingTurns: 1, isPaused: true), .transcribing, "a turn recorded before the pause is still heard")
        XCTAssertEqual(MeetingLiveTranscriptStatus(waitingTurns: 4, isPaused: false), .catchingUp(4))
    }
}
