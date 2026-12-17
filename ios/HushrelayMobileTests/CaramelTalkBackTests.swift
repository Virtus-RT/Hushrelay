import CaramelTTS
import XCTest
@testable import Hushrelay

final class CaramelTalkBackTests: XCTestCase {
    func testSpeechUsesSentenceBoundariesAndPreservesPauses() {
        XCTAssertEqual(SpokenReply.sentences("Good morning. How <p:200> are you?"),
                       ["Good morning.", "How <p:200> are you?"])
        XCTAssertEqual(SpokenReply.sentences("Hello there"), ["Hello there"])
        XCTAssertTrue(SpokenReply.sentences("   ").isEmpty)
    }

    func testInterruptionIgnoresResidualEchoAndClicks() {
        var detector = VoiceInterruptionDetector()
        for _ in 0..<4 { detector.sample(db: -42, duration: 0.1) }
        for _ in 0..<20 {
            detector.sample(db: -58, duration: 0.05)
            detector.sample(db: -21, duration: 0.04)
            detector.sample(db: -62, duration: 0.08)
        }
        XCTAssertFalse(detector.detected)
        for _ in 0..<4 { detector.sample(db: -31, duration: 0.05) }
        XCTAssertTrue(detector.detected)
    }

    func testInterruptedCaptureKeepsOnsetAndBoundsPreRoll() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let source = VoiceChatSamples(rate: 16000)
        let quiet = Array(repeating: Float(0), count: 800)
        let speech = Array(repeating: Float(0.2), count: 800)
        for _ in 0..<40 { quiet.withUnsafeBufferPointer(source.append) }
        XCTAssertFalse(source.detected)
        for _ in 0..<4 { speech.withUnsafeBufferPointer(source.append) }
        XCTAssertTrue(source.detected)
        XCTAssertEqual(source.duration, 0.5, accuracy: 0.001)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try source.commit(to: url)
        quiet.withUnsafeBufferPointer(source.append)
        source.finish()
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.count, 44 + 8800 * 2)
        XCTAssertTrue(data[44..<(44 + 4800 * 2)].allSatisfy { $0 == 0 })
        XCTAssertTrue(data[(44 + 4800 * 2)..<(44 + 8000 * 2)].contains { $0 != 0 })
        var endpoint = VoiceChatEndpoint(speechAlreadyDetected: true)
        XCTAssertEqual(endpoint.sample(db: -70, at: 1.7), .send)
    }

    func testVoiceChatSendsAfterSpeechAndAPause() {
        var endpoint = VoiceChatEndpoint()
        for tick in 1...12 {
            XCTAssertEqual(endpoint.sample(db: -23, at: Double(tick) / 20), .listen)
        }
        XCTAssertEqual(endpoint.sample(db: -70, at: 1.5), .listen)
        XCTAssertEqual(endpoint.sample(db: -23, at: 1.6), .listen)
        XCTAssertEqual(endpoint.sample(db: -70, at: 2.5), .listen)
        XCTAssertEqual(endpoint.sample(db: -70, at: 2.8), .send)
    }

    func testVoiceChatDoesNotSendSilenceOrAnIsolatedClick() {
        var endpoint = VoiceChatEndpoint()
        XCTAssertEqual(endpoint.sample(db: -60, at: 0.5), .listen)
        XCTAssertEqual(endpoint.sample(db: -10, at: 0.55), .listen)
        XCTAssertEqual(endpoint.sample(db: -60, at: 3), .listen)
        XCTAssertEqual(endpoint.sample(db: -60, at: 12), .timeout)
    }

    func testVoiceChatFollowsQuietSpeechAndTrailingSyllables() {
        var endpoint = VoiceChatEndpoint()
        for tick in 1...10 {
            XCTAssertEqual(endpoint.sample(db: -70, at: Double(tick) / 20), .listen)
        }
        for tick in 11...19 {
            XCTAssertEqual(endpoint.sample(db: -54, at: Double(tick) / 20), .listen)
        }
        XCTAssertEqual(endpoint.sample(db: -64, at: 1.75), .listen)
        XCTAssertEqual(endpoint.sample(db: -70, at: 2.4), .listen)
        XCTAssertEqual(endpoint.sample(db: -70, at: 2.9), .send)
    }

    func testVoiceChatBoundsContinuousSpeech() {
        var endpoint = VoiceChatEndpoint()
        for tick in 1..<300 {
            XCTAssertEqual(endpoint.sample(db: -17, at: Double(tick) / 10), .listen)
        }
        XCTAssertEqual(endpoint.sample(db: -17, at: 30), .send)
    }

    func testSpokenReplyCleansMarkdownAndKeepsSpeech() {
        let raw = "**Sure!** I’d love to help — `right now`…"
        XCTAssertEqual(SpokenReply.clean(raw), "Sure! I'd love to help, right now...")
    }

    func testSpokenReplyDropsAssistantLabelAndTruncates() {
        XCTAssertEqual(SpokenReply.clean("Assistant: Hello there."), "Hello there.")
        let long = String(repeating: "This is a sentence. ", count: 40)
        let cleaned = SpokenReply.clean(long)
        XCTAssertLessThanOrEqual(cleaned.count, 320)
        XCTAssertTrue(cleaned.hasSuffix("."))
    }

    func testTalkBackSettingsDefaultOffAndPersist() throws {
        let suite = "CaramelTalkBackTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = CaramelTalkBackSettings(defaults: defaults)
        XCTAssertFalse(settings.isEnabled)
        XCTAssertEqual(settings.voice, "caramel-2-female")
        XCTAssertEqual(settings.tone, "normal")
        settings.isEnabled = true
        settings.voice = "caramel-2-male"
        settings.tone = "happy"
        let reread = CaramelTalkBackSettings(defaults: defaults)
        XCTAssertTrue(reread.isEnabled)
        XCTAssertEqual(reread.voice, "caramel-2-male")
        XCTAssertEqual(reread.tone, "happy")
    }

    @MainActor
    func testCaramelCheckpointIsBundled() throws {
        guard let weights = CaramelTalkBackController.bundledWeightsDirectory() else {
            throw XCTSkip("Optional voice checkpoint absent. Run ios/scripts/fetch-caramel.sh")
        }
        for file in ["model.safetensors", "vocoder.safetensors", "voices.safetensors", "tokenizer.json", "config.json"] {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: weights.appendingPathComponent(file).path),
                "missing \(file)")
        }
    }

    @MainActor
    func testCaramelSpeaksOnDevice() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("MLX's Metal backend needs a physical iPhone; the Simulator has no usable MLX device")
        #else
        guard let weights = CaramelTalkBackController.bundledWeightsDirectory() else {
            throw XCTSkip("Optional voice checkpoint absent. Run ios/scripts/fetch-caramel.sh")
        }
        let engine = try CaramelEngine(weightsDirectory: weights)
        let audio = try engine.generate(
            text: "Hi there. Caramel is running on the iPhone.",
            voice: "caramel-2-female",
            tone: .happy,
            seed: 697,
            steps: 7)
        XCTAssertEqual(audio.sampleRate, 48000)
        XCTAssertGreaterThan(audio.duration, 0.5)
        let peak = audio.samples.map { abs($0) }.max() ?? 0
        XCTAssertGreaterThan(peak, 0.05)
        XCTAssertLessThanOrEqual(peak, Float(CaramelMastering.ceiling) + 0.002)
        #endif
    }

    @MainActor
    func testDisabledControllerIgnoresSpeechRequests() async {
        let output = SilentOutput()
        let controller = CaramelTalkBackController(settings: .init(defaults: nil), player: output)
        controller.draft = "Hello"
        controller.speakDraft()
        controller.transcriptDidArrive("Hello")
        await Task.yield()
        XCTAssertEqual(controller.state, .idle)
        XCTAssertTrue(controller.replyText.isEmpty)
        XCTAssertEqual(output.count, 0)
    }

    @MainActor
    func testDisablingCancelsPendingReplyAndClearsDraft() async {
        let output = SilentOutput()
        let controller = CaramelTalkBackController(settings: .init(defaults: nil), player: output)
        controller.isEnabled = true
        controller.draft = "Hello"
        controller.speakDraft()
        controller.isEnabled = false
        await Task.yield()
        XCTAssertTrue(controller.draft.isEmpty)
        XCTAssertTrue(controller.replyText.isEmpty)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(output.count, 0)
    }

    @MainActor
    func testBuiltInQuestionsAreSpecific() {
        XCTAssertNotNil(CaramelReplyWriter.builtInAnswer("What is Hush Relay?"))
        XCTAssertNil(CaramelReplyWriter.builtInAnswer("What is Hushrelay doing tomorrow?"))
    }

    @MainActor
    func testHushrelayAnswerStreamsOnDevice() async throws {
        try await checkStream(prompt: "What is Hush Relay?", attachFixture: true)
    }

    @MainActor
    func testOnDeviceConversationStreamsWithoutPlayback() async throws {
        guard CaramelTalkBackController.runtimeSupported else { throw XCTSkip("Physical iPhone required") }
        let availability = CaramelReplyAvailability.current
        guard availability.isAvailable || CaramelTalkBackController.hasLocalReplies else { throw XCTSkip(availability.reason ?? "Answers unavailable") }
        try await checkStream(prompt: "Hushrelay, can you say hello in one short sentence?", attachFixture: false)
    }

    @MainActor
    private func checkStream(prompt: String, attachFixture: Bool) async throws {
        guard CaramelTalkBackController.runtimeSupported else { throw XCTSkip("Physical iPhone required") }
        let output = SilentOutput()
        let controller = CaramelTalkBackController(settings: .init(defaults: nil), player: output)
        controller.isEnabled = true
        defer { controller.isEnabled = false }
        guard controller.voiceRuntimeAvailable else {
            throw XCTSkip("Optional voice checkpoint absent. Run ios/scripts/fetch-caramel.sh")
        }
        let start = ContinuousClock.now
        controller.transcriptDidArrive(prompt)
        while !output.finished && start.duration(to: .now) < .seconds(90) {
            if case .failed(let reason) = controller.state { return XCTFail(reason) }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(output.finished)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.turns.count, 1)
        XCTAssertEqual(controller.turns.first?.user, prompt)
        XCTAssertFalse(controller.replyText.isEmpty)
        XCTAssertGreaterThan(output.count, 24000)
        XCTAssertGreaterThan(output.peak, 0.01)
        XCTAssertTrue(output.finite)
        XCTAssertEqual(output.buffers, SpokenReply.sentences(controller.replyText).count)
        if attachFixture {
            XCTAssertEqual(controller.replyText, CaramelReplyWriter.builtInAnswer(prompt))
            let fixture = XCTAttachment(data: CaramelWAV.pcm24(output.samples), uniformTypeIdentifier: "com.microsoft.waveform-audio")
            fixture.name = "Hushrelay-reply.wav"
            fixture.lifetime = .keepAlways
            add(fixture)
        }
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            print("Caramel metrics: test process peak \(info.ledger_phys_footprint_peak / 1_048_576) MiB")
        }
        let first = try XCTUnwrap(output.first)
        print("Caramel metrics: first PCM \(start.duration(to: first)), total \(start.duration(to: .now)), audio \(Double(output.count) / 48000) s")
    }
}

@MainActor
private final class SilentOutput: CaramelAudioOutput {
    var onDrained: (() -> Void)?
    var first: ContinuousClock.Instant?
    var buffers = 0
    var samples: [Float] = []
    var count: Int { samples.count }
    var peak: Float = 0
    var finite = true
    var finished = false
    func beginStream(chat: DictationController?) {}
    func enqueue(_ samples: [Float]) {
        if first == nil { first = .now }
        buffers += 1
        self.samples.append(contentsOf: samples)
        for sample in samples {
            finite = finite && sample.isFinite
            peak = max(peak, abs(sample))
        }
    }
    func finishStream() {
        finished = true
        onDrained?()
    }
    func stop() {}
}
