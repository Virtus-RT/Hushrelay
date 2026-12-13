import AVFAudio
import XCTest
@testable import Hushrelay

/// Speech-like audio for tests: a pulse train at a voice's pitch through three vowel formants, scaled by
/// the voice's vocal tract, with the vowel changing every quarter second. Deterministic for a seed.
enum SyntheticVoice {
    struct Voice {
        var pitch: Double
        var tract: Double
    }

    static let low = Voice(pitch: 105, tract: 1.0)
    static let high = Voice(pitch: 215, tract: 1.2)
    static let middle = Voice(pitch: 150, tract: 0.88)

    private static let vowels: [[Double]] = [
        [730, 1090, 2440], [270, 2290, 3010], [300, 870, 2240], [530, 1840, 2480], [640, 1190, 2390],
    ]

    static func speech(_ voice: Voice, seconds: Double, seed: UInt64) -> [Float] {
        let rate = 16_000.0
        var state = seed &* 6_364_136_223_846_793_005 &+ 1
        func random() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
        let count = Int(seconds * rate)
        var out = [Float](repeating: 0, count: count)
        var phase = 0.0
        var formants = vowels[0]
        var y1 = [Double](repeating: 0, count: 3)
        var y2 = [Double](repeating: 0, count: 3)
        for n in 0..<count {
            if n % 4_000 == 0 { formants = vowels[Int(random() * Double(vowels.count)) % vowels.count] }
            let t = Double(n) / rate
            phase += voice.pitch * (1 + 0.04 * sin(2 * .pi * 4 * t)) / rate
            var x = 0.0
            if phase >= 1 {
                phase -= 1
                x = 1
            }
            x += (random() - 0.5) * 0.02
            for k in 0..<3 {
                let frequency = formants[k] * voice.tract
                let r = exp(-.pi * Double(80 + 30 * k) / rate)
                let y = x + 2 * r * cos(2 * .pi * frequency / rate) * y1[k] - r * r * y2[k]
                y2[k] = y1[k]
                y1[k] = y
                x = y * (1 - r)
            }
            out[n] = Float(x)
        }
        let peak = out.map(abs).max() ?? 1
        return out.map { $0 / max(peak, 1e-6) * 0.3 }
    }
}

final class MeetingVoiceEmbedderTests: XCTestCase {
    private let embedder = SpectralVoiceEmbedder()

    func testSilenceGivesNoPrints() {
        XCTAssertTrue(embedder.prints(of: [Float](repeating: 0, count: 32_000)).isEmpty)
    }

    func testAShortChunkGivesNoPrints() {
        XCTAssertTrue(embedder.prints(of: SyntheticVoice.speech(SyntheticVoice.low, seconds: 0.5, seed: 1)).isEmpty)
    }

    func testWindowsOfOneVoiceAreMoreAlikeThanWindowsOfTwo() {
        let a1 = embedder.prints(of: SyntheticVoice.speech(SyntheticVoice.low, seconds: 6, seed: 1))
        let a2 = embedder.prints(of: SyntheticVoice.speech(SyntheticVoice.low, seconds: 6, seed: 2))
        let b1 = embedder.prints(of: SyntheticVoice.speech(SyntheticVoice.high, seconds: 6, seed: 3))
        XCTAssertGreaterThanOrEqual(a1.count, 6, "1.5 s windows every 0.75 s")
        XCTAssertEqual(a1.first?.count, SpectralVoiceEmbedder.dimensions)
        var stats = VoiceStandardizer(dimensions: SpectralVoiceEmbedder.dimensions)
        for print in a1 + a2 + b1 { stats.add(print.values) }
        let a = VoiceVector.unitMean(a1.map(stats.unit))
        let same = VoiceVector.unitMean(a2.map(stats.unit))
        let other = VoiceVector.unitMean(b1.map(stats.unit))
        XCTAssertGreaterThan(VoiceVector.dot(a, same), VoiceVector.dot(a, other) + 0.5)
    }
}

final class MeetingDiarizerTests: XCTestCase {
    private let embedder = SpectralVoiceEmbedder()

    private func prints(_ voice: SyntheticVoice.Voice, seconds: Double = 6, seed: UInt64) -> [MeetingVoicePrint] {
        embedder.prints(of: SyntheticVoice.speech(voice, seconds: seconds, seed: seed))
    }

    /// Lines alternating between `voices`, 6 s each; returns each line's live voice.
    @discardableResult
    private func alternate(_ diarizer: MeetingDiarizer, _ voices: [SyntheticVoice.Voice], lines: Int) -> [Int?] {
        (0..<lines).map { index in
            diarizer.add(
                segments: index..<index + 1, startMs: index * 6_000, endMs: index * 6_000 + 6_000,
                prints: prints(voices[index % voices.count], seed: UInt64(index + 10))
            )
        }
    }

    func testTwoVoicesAreToldApartLiveAndAtStop() {
        let diarizer = MeetingDiarizer()
        let live = alternate(diarizer, [SyntheticVoice.low, SyntheticVoice.high], lines: 10)
        XCTAssertEqual(live[0], 1, "the first voice heard is voice 1")
        XCTAssertEqual(live[1], 2)
        for index in 2..<10 { XCTAssertEqual(live[index], live[index % 2], "line \(index)") }

        let result = diarizer.finish()
        XCTAssertEqual(result.voiceCount, 2)
        for index in 0..<10 { XCTAssertEqual(result.voices[index], index % 2 == 0 ? 1 : 2, "line \(index)") }
    }

    func testAMeetingThatOpensWithOneVoiceIsLabelledAtStop() {
        let diarizer = MeetingDiarizer()
        let (a, b) = (SyntheticVoice.low, SyntheticVoice.high)
        let order = [a, a, a, b, a, b, b, a, b]
        var live: [Int?] = []
        for (index, voice) in order.enumerated() {
            live.append(diarizer.add(
                segments: index..<index + 1, startMs: index * 6_000, endMs: index * 6_000 + 6_000, prints: prints(voice, seed: UInt64(index + 40))
            ))
        }
        XCTAssertEqual(live[0], 1)
        XCTAssertLessThanOrEqual(live.compactMap { $0 }.max() ?? 0, 2, "no spurious live voices")
        let result = diarizer.finish()
        XCTAssertEqual(result.voiceCount, 2)
        for (index, voice) in order.enumerated() {
            XCTAssertEqual(result.voices[index], voice.pitch == SyntheticVoice.low.pitch ? 1 : 2, "line \(index)")
        }
    }

    func testThreeVoicesAreThree() {
        let diarizer = MeetingDiarizer()
        alternate(diarizer, [SyntheticVoice.low, SyntheticVoice.high, SyntheticVoice.middle], lines: 12)
        let result = diarizer.finish()
        XCTAssertEqual(result.voiceCount, 3)
        for index in 0..<12 { XCTAssertEqual(result.voices[index], index % 3 + 1, "line \(index)") }
    }

    func testOneVoiceGetsNoLabels() {
        let diarizer = MeetingDiarizer()
        alternate(diarizer, [SyntheticVoice.low], lines: 6)
        let result = diarizer.finish()
        XCTAssertEqual(result.voiceCount, 0, "a single speaker abstains cleanly, as on the Mac")
        XCTAssertTrue(result.voices.values.allSatisfy { $0 == nil })
    }

    func testALineWhereTwoVoicesShareTheWindowsAbstains() {
        let diarizer = MeetingDiarizer()
        alternate(diarizer, [SyntheticVoice.low, SyntheticVoice.high], lines: 8)
        let handOff = SyntheticVoice.speech(SyntheticVoice.low, seconds: 3, seed: 90)
            + SyntheticVoice.speech(SyntheticVoice.high, seconds: 3, seed: 91)
        XCTAssertNil(diarizer.add(segments: 8..<9, startMs: 48_000, endMs: 54_000, prints: embedder.prints(of: handOff)))
        let result = diarizer.finish()
        XCTAssertEqual(result.voiceCount, 2)
        XCTAssertEqual(result.voices[8], .some(nil), "overlap and hand-offs stay unattributed")
        XCTAssertEqual(result.voices[7], 2)
    }

    func testALineTooShortToJudgeAbstains() {
        let diarizer = MeetingDiarizer()
        alternate(diarizer, [SyntheticVoice.low, SyntheticVoice.high], lines: 8)
        let short = prints(SyntheticVoice.low, seconds: 1.2, seed: 77)
        XCTAssertEqual(short.count, 1)
        XCTAssertNil(diarizer.add(segments: 8..<9, startMs: 48_000, endMs: 49_200, prints: short))
        XCTAssertEqual(diarizer.finish().voices[8], .some(nil))
    }

    func testALowMarginLineAbstains() {
        var tuning = MeetingDiarizer.Tuning()
        tuning.minMargin = 3 // no line can win by this much: every line abstains
        let diarizer = MeetingDiarizer(tuning: tuning)
        alternate(diarizer, [SyntheticVoice.low, SyntheticVoice.high], lines: 8)
        let result = diarizer.finish()
        XCTAssertTrue(result.voices.values.allSatisfy { $0 == nil })
        XCTAssertEqual(result.voiceCount, 0)
    }

    func testEveryLineOfATurnGetsItsVoice() {
        let diarizer = MeetingDiarizer()
        alternate(diarizer, [SyntheticVoice.low, SyntheticVoice.high], lines: 8)
        // One turn the recognizer heard as three lines (pauses inside it): one voice for all three.
        diarizer.add(segments: 8..<11, startMs: 48_000, endMs: 54_000, prints: prints(SyntheticVoice.high, seed: 61))
        let result = diarizer.finish()
        XCTAssertEqual(result.voiceCount, 2)
        for index in 8..<11 { XCTAssertEqual(result.voices[index], 2, "line \(index)") }
    }

    func testAVoiceWithTooLittleSpeechIsDropped() {
        let diarizer = MeetingDiarizer()
        alternate(diarizer, [SyntheticVoice.low, SyntheticVoice.high], lines: 8)
        // One short line of a third voice: under 8 s of speech, so never a voice of its own.
        diarizer.add(segments: 8..<9, startMs: 48_000, endMs: 54_000, prints: prints(SyntheticVoice.middle, seed: 5))
        let result = diarizer.finish()
        XCTAssertEqual(result.voiceCount, 2)
        XCTAssertNotEqual(result.voices[8] ?? nil, 3)
    }

    func testEveryPrintIsZeroedAtStop() {
        let diarizer = MeetingDiarizer()
        var held: [MeetingVoicePrint] = []
        for index in 0..<6 {
            let lineprints = prints(index % 2 == 0 ? SyntheticVoice.low : SyntheticVoice.high, seed: UInt64(index))
            held += lineprints
            diarizer.add(segments: index..<index + 1, startMs: index * 6_000, endMs: index * 6_000 + 6_000, prints: lineprints)
        }
        XCTAssertGreaterThan(diarizer.heldPrints, 0)
        XCTAssertFalse(held.contains { $0.isZeroed })
        _ = diarizer.finish()
        XCTAssertEqual(diarizer.heldPrints, 0)
        XCTAssertTrue(held.allSatisfy(\.isZeroed), "no voice print outlives the meeting")
    }

    func testVoicePrintsCannotBeEncodedOrPrinted() {
        let print = MeetingVoicePrint([0.5, 0.25])
        XCTAssertFalse((print as Any) is Encodable)
        XCTAssertFalse((print as Any) is CustomStringConvertible)
        XCTAssertFalse(String(describing: print).contains("0.5"))
    }

    func testChunkSamplesAreReadAndTheFileIsLeftForTheCallerToDelete() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("diarize-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let samples = SyntheticVoice.speech(SyntheticVoice.low, seconds: 3, seed: 4)
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (index, sample) in samples.enumerated() { buffer.floatChannelData![0][index] = sample }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let prints = MeetingChunkSamples.prints(url, embedder: SpectralVoiceEmbedder())
        XCTAssertGreaterThanOrEqual(prints.count, 2)
    }
}

final class MeetingSpeakerNameTests: XCTestCase {
    func testANameIsOneCleanLine() {
        XCTAssertEqual(HushrelayMeetingSpeakerName.parse("  Priya \n  Patel "), "Priya Patel")
        XCTAssertEqual(HushrelayMeetingSpeakerName.parse("**Bob** <b>"), "Bob b")
        XCTAssertEqual(HushrelayMeetingSpeakerName.parse("Ana\u{200B}"), "Ana")
        XCTAssertEqual(HushrelayMeetingSpeakerName.parse(String(repeating: "x", count: 100))?.count, 64)
        XCTAssertEqual(HushrelayMeetingSpeakerName.parse("José"), "José")
    }

    func testHushrelaysOwnLabelsAreNeverNames() {
        for reserved in ["You", "you", "YOU", "Them", "Speaker", "Notes", "Speaker 2", "speaker 12", "SPEAKER 1"] {
            XCTAssertNil(HushrelayMeetingSpeakerName.parse(reserved), reserved)
        }
        XCTAssertEqual(HushrelayMeetingSpeakerName.parse("Speaker Two"), "Speaker Two")
        XCTAssertEqual(HushrelayMeetingSpeakerName.parse("Speaker 2a"), "Speaker 2a")
        XCTAssertEqual(HushrelayMeetingSpeakerName.parse("Yourself"), "Yourself")
    }

    func testANameThatDrawsNothingIsNoName() {
        XCTAssertNil(HushrelayMeetingSpeakerName.parse(""))
        XCTAssertNil(HushrelayMeetingSpeakerName.parse("   "))
        XCTAssertNil(HushrelayMeetingSpeakerName.parse("\u{200B}\u{200D}\u{FE0F}"))
        XCTAssertNil(HushrelayMeetingSpeakerName.parse("**"))
    }

    func testTheWriterLeavesReservedLabelsOut() throws {
        var meeting = HushrelayMeeting(id: "abc-1", start: HushrelayMeetingStart(utcMs: 1_790_000_500_000, offsetSeconds: 0), durationMs: 10_000)
        meeting.speakers = [
            HushrelayMeetingSpeaker(id: "s1", name: "You"),
            HushrelayMeetingSpeaker(id: "s2", name: "Speaker 2"),
            HushrelayMeetingSpeaker(id: "s3", name: "Priya"),
        ]
        meeting.segments = [HushrelayMeetingSegment(startMs: 0, endMs: 10, source: .room, text: "hi", cleaned: "hi", speaker: "s2")]
        let output = try HushrelayMeetingWriter.write(meeting, appVersion: "1.0")
        XCTAssertEqual(output.meeting.speakers, [HushrelayMeetingSpeaker(id: "s3", name: "Priya")])
        XCTAssertNil(output.meeting.segments.first?.speaker)
        XCTAssertTrue(output.notExported.contains(HushrelayMeetingSkip(path: "speakers[0]", reason: .badField)))
        XCTAssertTrue(output.notExported.contains(HushrelayMeetingSkip(path: "speakers[1]", reason: .badField)))
    }
}

final class MeetingVoicesTests: XCTestCase {
    private func stored(speakers: [String?]) -> StoredMeeting {
        var meeting = HushrelayMeeting(id: "abc-1", start: HushrelayMeetingStart(utcMs: 1_790_000_500_000, offsetSeconds: 0), durationMs: 60_000)
        meeting.segments = speakers.enumerated().map { index, speaker in
            HushrelayMeetingSegment(startMs: index * 5_000, endMs: index * 5_000 + 4_000, source: .room, text: "line \(index)", cleaned: "line \(index)", speaker: speaker)
        }
        let numbers = Set(speakers.compactMap { $0 }.compactMap { Int($0.dropFirst()) })
        return StoredMeeting(meeting: meeting, status: .complete, voices: numbers.sorted().map { MeetingVoice(number: $0) })
    }

    func testLabels() {
        XCTAssertEqual(MeetingVoice(number: 2).label, "Speaker 2")
        XCTAssertEqual(MeetingVoice(number: 2, isRecorder: true).label, "You")
        XCTAssertEqual(MeetingVoice(number: 2, name: "Priya").label, "Priya")
        XCTAssertEqual(MeetingVoice(number: 2, name: "Priya", isRecorder: true).label, "Priya (you)")
    }

    func testThisIsMeMarksOneVoiceOnly() {
        var meeting = stored(speakers: ["s1", "s2", "s1"])
        MeetingVoices.markRecorder("s1", in: &meeting)
        MeetingVoices.markRecorder("s2", in: &meeting)
        XCTAssertEqual(meeting.voices.filter(\.isRecorder).map(\.id), ["s2"])
        MeetingVoices.markRecorder(nil, in: &meeting)
        XCTAssertFalse(meeting.voices.contains(where: \.isRecorder))
    }

    func testRenameRefusesReservedLabelsAndKeepsOwnersInStep() {
        var meeting = stored(speakers: ["s1", "s2"])
        meeting.meeting.summary = HushrelayMeetingSummary(
            text: "Done.", nextSteps: [HushrelayMeetingNextStep(text: "Send notes", owner: "Speaker 2")]
        )
        XCTAssertFalse(MeetingVoices.rename("s2", to: "Speaker 1", in: &meeting))
        XCTAssertFalse(MeetingVoices.rename("s2", to: "you", in: &meeting))
        XCTAssertNil(meeting.voices[1].name)
        XCTAssertTrue(MeetingVoices.rename("s2", to: "  Priya ", in: &meeting))
        XCTAssertEqual(meeting.voices[1].name, "Priya")
        XCTAssertEqual(meeting.meeting.speakers, [HushrelayMeetingSpeaker(id: "s2", name: "Priya")])
        XCTAssertEqual(meeting.meeting.summary?.nextSteps.first?.owner, "Priya")
        XCTAssertTrue(MeetingVoices.rename("s2", to: "", in: &meeting))
        XCTAssertNil(meeting.voices[1].name)
        XCTAssertTrue(meeting.meeting.speakers.isEmpty)
    }

    func testStopsLabelsKeepNamesGivenWhileRecording() {
        var meeting = stored(speakers: ["s1", "s2", "s1", "s2"])
        MeetingVoices.rename("s2", to: "Maya", in: &meeting)
        MeetingVoices.markRecorder("s2", in: &meeting)
        // The final pass hears the voices the other way round.
        let result = MeetingDiarizer.Result(voices: [0: 2, 1: 1, 2: 2, 3: nil], voiceCount: 2)
        MeetingVoices.apply(result, to: &meeting)
        XCTAssertEqual(meeting.meeting.segments.map(\.speaker), ["s2", "s1", "s2", nil])
        let maya = meeting.voices.first { $0.name == "Maya" }
        XCTAssertEqual(maya?.id, "s1", "Maya's lines are now voice 1")
        XCTAssertEqual(maya?.isRecorder, true)
    }

    func testOneVoiceAtStopClearsEveryLabel() {
        var meeting = stored(speakers: ["s1", "s2"])
        MeetingVoices.apply(MeetingDiarizer.Result(voices: [0: nil, 1: nil], voiceCount: 0), to: &meeting)
        XCTAssertTrue(meeting.voices.isEmpty)
        XCTAssertTrue(meeting.meeting.segments.allSatisfy { $0.speaker == nil })
    }

    func testOnlyNamedSpeakersReachTheFile() throws {
        var meeting = stored(speakers: ["s1", "s2", nil])
        MeetingVoices.rename("s2", to: "Priya", in: &meeting)
        let exported = MeetingVoices.exportable(meeting.meeting)
        XCTAssertEqual(exported.segments.map(\.speaker), [nil, "s2", nil])
        let output = try HushrelayMeetingWriter.write(exported, appVersion: "1.0")
        XCTAssertTrue(output.notExported.isEmpty)
        XCTAssertEqual(output.meeting.speakers.map(\.name), ["Priya"])
        let text = String(decoding: output.data, as: UTF8.self)
        XCTAssertFalse(text.contains("Speaker 1"))
    }

    func testAMeetingSavedBeforeVoicesReadsWithNone() throws {
        let old = StoredMeeting(
            meeting: HushrelayMeeting(id: "abc-1", start: HushrelayMeetingStart(utcMs: 1, offsetSeconds: 0), durationMs: 1),
            status: .complete
        )
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        json.removeValue(forKey: "voices")
        let decoded = try JSONDecoder().decode(StoredMeeting.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded, old)
        XCTAssertTrue(decoded.voices.isEmpty)
    }

    func testShownNeedsTwoVoicesOrAChoice() {
        XCTAssertTrue(MeetingVoices.shown(stored(speakers: ["s1", "s1"])).isEmpty)
        XCTAssertEqual(MeetingVoices.shown(stored(speakers: ["s1", "s2"])).count, 2)
        var one = stored(speakers: ["s1"])
        MeetingVoices.markRecorder("s1", in: &one)
        XCTAssertEqual(MeetingVoices.shown(one).count, 1)
    }
}
