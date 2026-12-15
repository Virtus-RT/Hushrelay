import AVFoundation
import UniformTypeIdentifiers
import XCTest
@testable import Hushrelay

/// Labs › Import audio and video: which files are taken, the queue, the checks every file passes,
/// real audio and video files read through the meeting's turn writer, the hand-off folder, and what
/// the shortcuts return. No microphone and no speech model: the transcriber is a stand-in.
@MainActor
final class MeetingMediaImportTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingMediaImportTests-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Classification

    func testAudioAndVideoAreToldApartByTypeAndEverythingElseIsRefused() {
        for ext in ["m4a", "mp3", "wav", "aiff", "caf", "aac"] {
            XCTAssertEqual(MeetingMediaKind.of(URL(fileURLWithPath: "/x/memo.\(ext)")), .audio, ext)
        }
        for ext in ["mov", "mp4", "m4v"] {
            XCTAssertEqual(MeetingMediaKind.of(URL(fileURLWithPath: "/x/clip.\(ext)")), .video, ext)
        }
        for ext in ["json", "txt", "hushrelaymeeting", "hushrelaywords", "pdf", "jpg", ""] {
            XCTAssertNil(MeetingMediaKind.of(URL(fileURLWithPath: "/x/file.\(ext)")), ext)
        }
        XCTAssertEqual(MeetingMediaKind.of(URL(fileURLWithPath: "/x/LOUD.M4A")), .audio, "the extension's case doesn't matter")
        XCTAssertEqual(MeetingMediaKind.of(UTType("com.apple.m4a-audio")), .audio, "what Voice Memos shares")
        XCTAssertEqual(MeetingMediaKind.of(UTType.quickTimeMovie), .video)
        XCTAssertNil(MeetingMediaKind.of(nil as UTType?))
        XCTAssertEqual(MeetingIntentFile.kind(type: nil, filename: "call.mp3"), .audio, "a shortcut's file without a type")
        XCTAssertEqual(MeetingIntentFile.kind(type: .mpeg4Movie, filename: "noext"), .video)
        XCTAssertNil(MeetingIntentFile.kind(type: .plainText, filename: "notes.txt"))
    }

    func testFileChecksInOrder() {
        let ok = MeetingMediaFileFacts(exists: true, kind: .audio)
        XCTAssertNil(MeetingMediaCheck.file(ok))
        XCTAssertEqual(MeetingMediaCheck.file(MeetingMediaFileFacts(exists: false, kind: .audio)), .missing)
        XCTAssertEqual(MeetingMediaCheck.file(MeetingMediaFileFacts(exists: true, isDirectory: true, kind: .audio)), .folder)
        XCTAssertEqual(MeetingMediaCheck.file(MeetingMediaFileFacts(exists: true, kind: nil)), .unsupported)
        XCTAssertEqual(
            MeetingMediaCheck.file(MeetingMediaFileFacts(exists: true, isUbiquitous: true, isDownloaded: false, kind: .video)),
            .notDownloaded, "an iCloud file that isn't on this iPhone yet"
        )
        XCTAssertNil(MeetingMediaCheck.file(MeetingMediaFileFacts(exists: true, isUbiquitous: true, isDownloaded: true, kind: .video)))
    }

    func testAssetChecks() {
        let ok = MeetingMediaAssetFacts(kind: .video, isReadable: true, isProtected: false, audioTracks: 1, durationMs: 60_000)
        XCTAssertNil(MeetingMediaCheck.asset(ok))
        var facts = ok
        facts.isProtected = true
        XCTAssertEqual(MeetingMediaCheck.asset(facts), .protected, "DRM: bought or rented media")
        facts = ok
        facts.audioTracks = 0
        XCTAssertEqual(MeetingMediaCheck.asset(facts), .noAudio, "a video without sound")
        facts.kind = .audio
        XCTAssertEqual(MeetingMediaCheck.asset(facts), .unreadable, "an audio file with no sound track is broken")
        facts = ok
        facts.isReadable = false
        XCTAssertEqual(MeetingMediaCheck.asset(facts), .unreadable)
        facts = ok
        facts.durationMs = 0
        XCTAssertEqual(MeetingMediaCheck.asset(facts), .empty)
        facts.durationMs = MeetingMediaCheck.maxDurationMs + 1
        XCTAssertEqual(MeetingMediaCheck.asset(facts), .tooLong)
        facts.durationMs = MeetingMediaCheck.maxDurationMs
        XCTAssertNil(MeetingMediaCheck.asset(facts))
    }

    func testRealFileFacts() throws {
        let missing = folder.appendingPathComponent("gone.m4a")
        XCTAssertEqual(MeetingMediaCheck.file(MeetingMediaCheck.facts(of: missing)), .missing)
        let directory = folder.appendingPathComponent("album.m4a", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCTAssertEqual(MeetingMediaCheck.file(MeetingMediaCheck.facts(of: directory)), .folder)
        let wav = try writeWAV(named: "memo.wav", sampleRate: 16_000, channels: 1, pattern: [(1, 0.5)])
        let facts = MeetingMediaCheck.facts(of: wav)
        XCTAssertEqual(facts.kind, .audio)
        XCTAssertFalse(facts.isUbiquitous)
        XCTAssertNil(MeetingMediaCheck.file(facts))
    }

    func testEveryProblemSaysWhatToDoInWords() {
        let all: [MeetingMediaProblem] = [.missing, .folder, .notDownloaded, .unsupported, .protected, .noAudio, .unreadable, .empty, .tooLong, .noSpeech]
        XCTAssertEqual(Set(all.map(\.message)).count, all.count)
        for problem in all { XCTAssertTrue(problem.message.hasSuffix("."), "\(problem)") }
    }

    // MARK: Queue

    private func entry(_ path: String, _ origin: MeetingMediaQueue.Origin = .picked) -> MeetingMediaQueue.Entry {
        MeetingMediaQueue.Entry(url: URL(fileURLWithPath: path), name: path, kind: .audio, origin: origin)
    }

    func testTheQueueKeepsOrderTakesEachFileOnceAndStopsAtItsLimit() {
        var queue = MeetingMediaQueue()
        XCTAssertNil(queue.next)
        XCTAssertEqual(queue.add([entry("/a.m4a"), entry("/b.m4a"), entry("/a.m4a")]), 0)
        XCTAssertEqual(queue.entries.map(\.name), ["/a.m4a", "/b.m4a"], "a file picked twice waits once")
        queue.add([entry("/a.m4a"), entry("/c.m4a")])
        XCTAssertEqual(queue.entries.map(\.name), ["/a.m4a", "/b.m4a", "/c.m4a"])
        queue.add([entry("/shared.m4a", .staged("one")), entry("/other.m4a", .staged("one"))])
        XCTAssertEqual(queue.count, 4, "a hand-off is one entry however it is seen")
        XCTAssertEqual(queue.next?.name, "/a.m4a")
        queue.remove(queue.next!.id)
        XCTAssertEqual(queue.next?.name, "/b.m4a")

        var full = MeetingMediaQueue()
        let many = (0..<(MeetingMediaQueue.limit + 3)).map { entry("/f\($0).wav") }
        XCTAssertEqual(full.add(many), 3)
        XCTAssertEqual(full.count, MeetingMediaQueue.limit)
        XCTAssertEqual(full.entries.last?.name, "/f\(MeetingMediaQueue.limit - 1).wav")
        full.removeAll()
        XCTAssertTrue(full.isEmpty)
    }

    // MARK: Transcribing real files

    func testAWAVBecomesAMeetingOfTimedTurnsAndNoAudioIsLeft() async throws {
        let wav = try writeWAV(named: "Standup notes.wav", sampleRate: 48_000, channels: 1, pattern: [(5, 0.5), (3, 0.0001), (4, 0.5)])
        let transcriber = StandInTranscriber()
        var fractions: [Double] = []
        let stored = try await transcription(wav, transcriber: transcriber) { fractions.append($0) }.run()

        XCTAssertEqual(transcriber.heard.count, 2, "two stretches of speech, the silence never transcribed")
        XCTAssertEqual(stored.meeting.segments.count, 2)
        XCTAssertEqual(Double(stored.meeting.segments[0].startMs), 0, accuracy: 150)
        XCTAssertEqual(Double(stored.meeting.segments[1].startMs), 7_650, accuracy: 200, "timed from the file, not the clock")
        XCTAssertEqual(Double(stored.meeting.durationMs), 12_000, accuracy: 50)
        XCTAssertEqual(stored.meeting.title, "Standup notes", "named after the file")
        XCTAssertEqual(stored.status, .queued, "its summary is written next, as after Stop")
        XCTAssertTrue(stored.fromMedia)
        XCTAssertFalse(stored.imported, "not a meeting file")
        XCTAssertEqual(stored.language, "en-US")
        XCTAssertEqual(stored.meeting.cleanup, .rules)
        XCTAssertEqual(stored.meeting.start.utcMs, Int(Self.now.timeIntervalSince1970 * 1000), "a WAV says nothing of when it was made")
        XCTAssertEqual(fractions.last ?? 0, 1, accuracy: 0.01)
        XCTAssertEqual(fractions, fractions.sorted(), "progress only goes forward")
        for url in transcriber.heard {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "each turn is deleted once heard")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: wav.path), "the file itself is read where it is and left alone")
    }

    func testCompressedStereoAudioIsMixedAndResampled() async throws {
        let m4a = try writeAudio(named: "interview.m4a", settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
        ], sampleRate: 44_100, channels: 2, pattern: [(4, 0.5), (3, 0.0001), (4, 0.5)])
        let transcriber = StandInTranscriber()
        let stored = try await transcription(m4a, transcriber: transcriber).run()
        XCTAssertEqual(stored.meeting.segments.count, 2)
        XCTAssertEqual(Double(stored.meeting.segments[1].startMs), 6_650, accuracy: 300)
        for format in transcriber.formats {
            XCTAssertEqual(format.sampleRate, 16_000)
            XCTAssertEqual(format.channelCount, 1)
        }
    }

    func testAMeetingWaitsBetweenTurnsWhileTheSpeechModelIsTaken() async throws {
        let wav = try writeWAV(named: "busy.wav", sampleRate: 16_000, channels: 1, pattern: [(3, 0.5), (2, 0.0001), (3, 0.5)])
        let transcriber = StandInTranscriber()
        var free = false
        var asked = 0
        let job = Task { @MainActor in
            try await MeetingMediaTranscription(
                url: wav, name: "busy", kind: .audio, transcriber: transcriber,
                canUseModel: {
                    asked += 1
                    return free
                },
                progress: { _ in }, now: Self.now
            ).run()
        }
        try await Task.sleep(for: .milliseconds(1_200))
        XCTAssertTrue(transcriber.heard.isEmpty, "dictation or a meeting has the model: nothing is transcribed")
        XCTAssertGreaterThan(asked, 1)
        free = true
        let stored = try await job.value
        XCTAssertEqual(stored.meeting.segments.count, 2)
    }

    func testSilenceIsNoSpeech() async throws {
        let wav = try writeWAV(named: "quiet.wav", sampleRate: 16_000, channels: 1, pattern: [(4, 0.0001)])
        await assertProblem(.noSpeech, try await transcription(wav, transcriber: StandInTranscriber()).run())
    }

    func testAFileTheModelCantHearAtAllIsUnreadableNotSilent() async throws {
        let wav = try writeWAV(named: "garbled.wav", sampleRate: 16_000, channels: 1, pattern: [(3, 0.5)])
        let transcriber = StandInTranscriber()
        transcriber.failure = CocoaError(.fileReadCorruptFile)
        await assertProblem(.unreadable, try await transcription(wav, transcriber: transcriber).run())
        XCTAssertEqual(transcriber.heard.count, 1)
    }

    func testAMissingFileIsMissing() async {
        let gone = folder.appendingPathComponent("deleted.m4a")
        await assertProblem(.missing, try await transcription(gone, transcriber: StandInTranscriber()).run())
    }

    func testAFileThatIsntAudioInsideIsUnreadable() async throws {
        let fake = folder.appendingPathComponent("notes.m4a")
        try Data("not audio at all".utf8).write(to: fake)
        await assertProblem(.unreadable, try await transcription(fake, transcriber: StandInTranscriber()).run())
    }

    func testAVideoWithoutSoundIsRefusedBeforeAnythingIsTranscribed() async throws {
        let movie = try writeSilentMovie(named: "screen recording.mov")
        let transcriber = StandInTranscriber()
        await assertProblem(.noAudio, try await transcription(movie, kind: .video, transcriber: transcriber).run())
        XCTAssertTrue(transcriber.heard.isEmpty)
    }

    func testACancelledImportLeavesNoAudio() async throws {
        let wav = try writeWAV(named: "long.wav", sampleRate: 16_000, channels: 1, pattern: Array(repeating: [(3.0, Float(0.5)), (2.0, Float(0.0001))], count: 30).flatMap { $0 })
        let transcriber = StandInTranscriber()
        transcriber.delay = .milliseconds(200)
        let job = Task { @MainActor in try await transcription(wav, transcriber: transcriber).run() }
        try await Task.sleep(for: .milliseconds(500))
        job.cancel()
        let result = await job.result
        XCTAssertThrowsError(try result.get())
        XCTAssertLessThan(transcriber.heard.count, 30)
        let leftovers = (try? FileManager.default.contentsOfDirectory(at: MeetingController.audioRoot, includingPropertiesForKeys: nil)) ?? []
        XCTAssertTrue(leftovers.filter { $0.lastPathComponent.hasPrefix("import-") }.isEmpty, "the turns' folder goes with the job")
    }

    func testAFileStartsWhenItsMetadataSaysItWasMade() {
        let made = Date(timeIntervalSince1970: 1_700_000_000)
        let meeting = MeetingMediaTranscription.newMeeting(start: made, title: "  \u{202E}Board review\n ")
        XCTAssertEqual(meeting.start.utcMs, 1_700_000_000_000)
        XCTAssertEqual(meeting.start.timeZone, TimeZone.current.identifier)
        XCTAssertEqual(meeting.title, "Board review", "a title holds no hidden or control characters")
        XCTAssertEqual(MeetingMediaTranscription.newMeeting(start: made, title: "   ").title, MeetingTitle.make(start: meeting.start))
    }

    // MARK: Hand-off

    func testTheHandoffStagesMovesOrCopiesAndForgets() throws {
        let handoff = MeetingMediaHandoff(folder: folder.appendingPathComponent("handoff"))
        let first = try writeWAV(named: "First memo.wav", sampleRate: 16_000, channels: 1, pattern: [(1, 0.5)])
        let second = try writeWAV(named: "second.wav", sampleRate: 16_000, channels: 1, pattern: [(1, 0.5)])
        let a = try handoff.stage(first, kind: .audio, source: .openIn, move: true, now: Date(timeIntervalSince1970: 2))
        let b = try handoff.stage(second, name: "Voice memo 3", kind: .audio, source: .share, move: false, now: Date(timeIntervalSince1970: 1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path), "moved: iOS's copy becomes the hand-off")
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path), "copied: the sender's file is untouched")
        XCTAssertEqual(a.name, "First memo")
        XCTAssertEqual(b.name, "Voice memo 3", "the sender's name wins over the temporary file's")
        let pending = handoff.pending()
        XCTAssertEqual(pending.map(\.item.id), [b.id, a.id], "oldest first")
        XCTAssertEqual(pending[0].media.pathExtension, "wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pending[0].media.path))

        // A folder still arriving (no manifest yet) isn't offered.
        try FileManager.default.createDirectory(at: handoff.folder.appendingPathComponent(UUID().uuidString.lowercased()), withIntermediateDirectories: true)
        XCTAssertEqual(handoff.pending().count, 2)

        handoff.remove(a.id)
        handoff.remove("../../escape")
        XCTAssertEqual(handoff.pending().map(\.item.id), [b.id])
    }

    func testAHandoffThatNeverFinishedArrivingIsDeletedOnceItIsOld() throws {
        let handoff = MeetingMediaHandoff(folder: folder.appendingPathComponent("handoff"))
        let memo = try writeWAV(named: "memo.wav", sampleRate: 16_000, channels: 1, pattern: [(1, 0.5)])
        let waiting = try handoff.stage(memo, kind: .audio, source: .share, move: false)
        // The share extension ended mid-copy: audio in a folder no manifest names.
        let abandoned = handoff.folder.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: memo, to: abandoned.appendingPathComponent("media.wav"))

        handoff.sweepAbandoned()
        XCTAssertTrue(FileManager.default.fileExists(atPath: abandoned.path), "it may still be arriving")
        handoff.sweepAbandoned(now: Date().addingTimeInterval(2 * 3600))
        XCTAssertFalse(FileManager.default.fileExists(atPath: abandoned.path), "no audio is left behind")
        XCTAssertEqual(handoff.pending().map(\.item.id), [waiting.id], "a file waiting to be transcribed stays, however old")
        XCTAssertTrue(FileManager.default.fileExists(atPath: handoff.pending()[0].media.path))
    }

    func testAFileAShortcutLeftBehindIsDeletedAtLaunch() throws {
        let leftovers = folder.appendingPathComponent("HushrelayIntentFiles", isDirectory: true)
        try FileManager.default.createDirectory(at: leftovers, withIntermediateDirectories: true)
        let memo = try writeWAV(named: "memo.wav", sampleRate: 16_000, channels: 1, pattern: [(1, 0.5)])
        try FileManager.default.copyItem(at: memo, to: leftovers.appendingPathComponent("left.wav"))
        MeetingIntentFile.sweep(folder: leftovers)
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftovers.path))
        XCTAssertEqual(MeetingIntentFile.folder.lastPathComponent, "HushrelayIntentFiles")
    }

    func testDisplayNamesHoldNoControlCharactersAndStayShort() {
        XCTAssertEqual(MeetingMediaHandoff.displayName(URL(fileURLWithPath: "/x/New Recording 12.m4a")), "New Recording 12")
        XCTAssertEqual(MeetingMediaHandoff.cleanName("a\u{0007}b\u{0000}c"), "abc")
        XCTAssertEqual(MeetingMediaHandoff.cleanName(String(repeating: "x", count: 500)).count, 120)
    }

    func testTheLabIsOffUntilTurnedOn() {
        let suite = "MeetingMediaImportTests-" + UUID().uuidString
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let settings = MeetingMediaImportSettings(suite: suite)
        XCTAssertFalse(settings.isEnabled)
        settings.isEnabled = true
        XCTAssertTrue(MeetingMediaImportSettings(suite: suite).isEnabled)
        XCTAssertEqual(MeetingMediaImportSettings.appGroup, KeyboardBridge.appGroup, "the share extension reads the same switch")
    }

    // MARK: Shortcuts

    func testAShortcutTranscribesShortFilesNowAndLeavesTheRestForTheApp() {
        XCTAssertEqual(MeetingMediaIntentPlan.decide(durationMs: 60_000, modelFree: true, importing: false), .now)
        XCTAssertEqual(MeetingMediaIntentPlan.decide(durationMs: nil, modelFree: true, importing: false), .now, "unknown length: try, under the deadline")
        XCTAssertEqual(MeetingMediaIntentPlan.decide(durationMs: MeetingMediaIntentPlan.directLimitMs, modelFree: true, importing: false), .now)
        XCTAssertEqual(MeetingMediaIntentPlan.decide(durationMs: 42 * 60_000, modelFree: true, importing: false), .queue(.long(minutes: 42)))
        XCTAssertEqual(MeetingMediaIntentPlan.decide(durationMs: 30_000, modelFree: false, importing: false), .queue(.busy), "dictation or a meeting comes first")
        XCTAssertEqual(MeetingMediaIntentPlan.decide(durationMs: 30_000, modelFree: true, importing: true), .queue(.busy), "one file at a time")
        XCTAssertTrue(MeetingMediaIntentPlan.Reason.long(minutes: 42).message.contains("42"))
        for reason in [MeetingMediaIntentPlan.Reason.long(minutes: 9), .busy, .slow] {
            XCTAssertTrue(reason.message.contains("Get last transcript"), "says how to get the transcript later")
        }
    }

    func testTheDeadlineAnswersWhetherOrNotTheWorkIsDone() async {
        let quick = Task { @MainActor () throws -> Int in 7 }
        guard case .finished(.success(7)) = await MeetingMediaDeadline.race(quick, deadline: .seconds(5)) else {
            return XCTFail("a quick job's answer")
        }
        let slow = Task { @MainActor () throws -> Int in
            try await Task.sleep(for: .seconds(30))
            return 1
        }
        let started = ContinuousClock.now
        guard case .timedOut = await MeetingMediaDeadline.race(slow, deadline: .milliseconds(200)) else {
            return XCTFail("a slow job times out")
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
        let result = await slow.result
        XCTAssertThrowsError(try result.get(), "and is cancelled")
    }

    func testTranscriptTextWithAndWithoutTimestamps() {
        var stored = Self.stored(id: "a", startMs: 0)
        stored.meeting.segments = [
            HushrelayMeetingSegment(startMs: 1_200, endMs: 2_000, source: .room, text: "um so hello", cleaned: "So hello."),
            HushrelayMeetingSegment(startMs: 65_000, endMs: 66_000, source: .room, text: "uh", cleaned: ""),
            HushrelayMeetingSegment(startMs: 3_725_000, endMs: 3_726_000, source: .room, text: "bye", cleaned: "Bye."),
        ]
        XCTAssertEqual(MeetingTranscriptText.render(stored, timestamps: false), "So hello.\nuh\nBye.", "a line of only fillers keeps what was heard")
        XCTAssertEqual(MeetingTranscriptText.render(stored, timestamps: true), "[0:01] So hello.\n[1:05] uh\n[1:02:05] Bye.")
        stored.meeting.segments[1].text = ""
        XCTAssertEqual(MeetingTranscriptText.render(stored, timestamps: false), "So hello.\nBye.", "an empty line is skipped")
        stored.meeting.title = "Q3: plan / review?"
        XCTAssertEqual(MeetingTranscriptText.fileName(stored), "Q3 plan  review.txt")
        stored.meeting.title = "..."
        XCTAssertEqual(MeetingTranscriptText.fileName(stored), "Transcript.txt")
    }

    func testTheTranscriptEntityCarriesTextAndTheSameTextAsAFile() throws {
        var stored = Self.stored(id: "e", startMs: 1_700_000_000_000)
        stored.meeting.title = "Design review"
        stored.meeting.segments = [HushrelayMeetingSegment(startMs: 0, endMs: 900, source: .room, text: "hi", cleaned: "Hi.")]
        let entity = HushrelayTranscriptEntity(stored, timestamps: true)
        XCTAssertEqual(entity.id, "e")
        XCTAssertEqual(entity.title, "Design review")
        XCTAssertEqual(entity.text, "[0:00] Hi.")
        XCTAssertEqual(entity.file.filename, "Design review.txt")
        XCTAssertEqual(String(data: entity.file.data, encoding: .utf8), entity.text)
        XCTAssertEqual(entity.date, Date(timeIntervalSince1970: 1_700_000_000))
    }

    func testTheLastTranscriptIsTheOneFinishedLast() {
        let suite = "MeetingMediaImportTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var older = Self.stored(id: "older", startMs: 1_000)
        var newer = Self.stored(id: "newer", startMs: 9_000)
        var recording = Self.stored(id: "recording", startMs: 20_000)
        recording.status = .recording
        let empty = Self.stored(id: "empty", startMs: 30_000)
        for index in [0, 1, 2] {
            let line = HushrelayMeetingSegment(startMs: 0, endMs: 1, source: .room, text: "x", cleaned: "X")
            if index == 0 { older.meeting.segments = [line] }
            if index == 1 { newer.meeting.segments = [line] }
            if index == 2 { recording.meeting.segments = [line] }
        }
        let all = [older, newer, recording, empty]
        XCTAssertEqual(MeetingLastTranscript.find(in: all, defaults: defaults)?.id, "newer", "nothing marked: the newest with lines")
        MeetingLastTranscript.mark("older", defaults: defaults)
        XCTAssertEqual(MeetingLastTranscript.find(in: all, defaults: defaults)?.id, "older", "an old file transcribed just now")
        MeetingLastTranscript.mark("deleted", defaults: defaults)
        XCTAssertEqual(MeetingLastTranscript.find(in: all, defaults: defaults)?.id, "newer")
        XCTAssertNil(MeetingLastTranscript.find(in: [recording, empty], defaults: defaults))
    }

    func testMeetingsSavedBeforeImportsReadAsRecorded() throws {
        let stored = Self.stored(id: "old", startMs: 5)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(stored)) as? [String: Any])
        json.removeValue(forKey: "fromMedia")
        let read = try JSONDecoder().decode(StoredMeeting.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(read.fromMedia)
        var imported = stored
        imported.fromMedia = true
        XCTAssertTrue(try JSONDecoder().decode(StoredMeeting.self, from: JSONEncoder().encode(imported)).fromMedia)
        XCTAssertTrue(MeetingFormat.subtitle(imported).contains("Transcribed from a file"))
    }

    // MARK: Helpers

    private static let now = Date(timeIntervalSince1970: 1_765_000_000)

    private static func stored(id: String, startMs: Int) -> StoredMeeting {
        let start = HushrelayMeetingStart(utcMs: startMs, offsetSeconds: 0, timeZone: "UTC")
        return StoredMeeting(meeting: HushrelayMeeting(id: id, start: start, durationMs: 0), status: .complete)
    }

    private func transcription(
        _ url: URL, kind: MeetingMediaKind = .audio, transcriber: StandInTranscriber, progress: @escaping @MainActor (Double) -> Void = { _ in }
    ) -> MeetingMediaTranscription {
        MeetingMediaTranscription(
            url: url, name: MeetingMediaHandoff.displayName(url), kind: kind, transcriber: transcriber,
            canUseModel: { true }, progress: progress, now: Self.now
        )
    }

    private func assertProblem(
        _ expected: MeetingMediaProblem, _ body: @autoclosure () async throws -> StoredMeeting, line: UInt = #line
    ) async {
        do {
            _ = try await body()
            XCTFail("expected \(expected)", line: line)
        } catch let problem as MeetingMediaProblem {
            XCTAssertEqual(problem, expected, line: line)
        } catch {
            XCTFail("unexpected \(error)", line: line)
        }
    }

    /// Speech-like tone (`amplitude` with short gaps between words) or near-silence, stretch by stretch.
    private func writeWAV(named name: String, sampleRate: Double, channels: Int, pattern: [(Double, Float)]) throws -> URL {
        try writeAudio(named: name, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ], sampleRate: sampleRate, channels: channels, pattern: pattern)
    }

    private func writeAudio(
        named name: String, settings: [String: Any], sampleRate: Double, channels: Int, pattern: [(Double, Float)]
    ) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: AVAudioChannelCount(channels), interleaved: false
        ))
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            var phase = 0
            for (seconds, amplitude) in pattern {
                var remaining = Int(seconds * sampleRate)
                while remaining > 0 {
                    let frames = min(4_096, remaining)
                    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
                    buffer.frameLength = AVAudioFrameCount(frames)
                    let half = Int(sampleRate / 2)
                    for channel in 0..<channels {
                        let samples = try XCTUnwrap(buffer.floatChannelData?[channel])
                        for index in 0..<frames {
                            let inGap = (phase + index) % half >= Int(Double(half) * 0.6)
                            samples[index] = (inGap ? 0.0001 : amplitude) * sin(2 * .pi * 440 * Float(phase + index) / Float(sampleRate))
                        }
                    }
                    try file.write(from: buffer)
                    phase += frames
                    remaining -= frames
                }
            }
        }
        return url
    }

    /// One second of black H.264 video and no sound track at all, as a screen recording without sound is.
    private func writeSilentMovie(named name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
        ])
        XCTAssertTrue(writer.canAdd(input))
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<10 {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.01) }
            var pixels: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixels)
            XCTAssertTrue(adaptor.append(try XCTUnwrap(pixels), withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)))
        }
        input.markAsFinished()
        let done = expectation(description: "movie written")
        writer.finishWriting { done.fulfill() }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(writer.status, .completed)
        return url
    }
}

/// Stands in for the speech model: says the same words for every turn, and remembers what it got.
@MainActor
private final class StandInTranscriber: MeetingTranscribing {
    var languageIdentifier = "en-US"
    var heard: [URL] = []
    var formats: [AVAudioFormat] = []
    var delay: Duration?
    var failure: (any Error)?

    func prepare(progress: @escaping @Sendable (String) -> Void) async throws {}

    func transcribe(_ audio: URL, vocabulary: [String]) async throws -> MeetingHeard? {
        heard.append(audio)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audio.path), "the turn exists while it is heard")
        if let file = try? AVAudioFile(forReading: audio) { formats.append(file.fileFormat) }
        if let delay { try await Task.sleep(for: delay) }
        if let failure { throw failure }
        return MeetingHeard(text: "hello there")
    }
}
