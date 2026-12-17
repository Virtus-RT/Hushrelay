import Foundation
import XCTest
@testable import CaramelTTS

final class CaramelTokenizerTests: XCTestCase {
    func testSampleTokenIDsMatchPython() throws {
        let tokenizer = try CaramelTokenizer.bundled()
        // Reference ids from `Tokenizer.from_file("weights/tokenizer.json")` applied the
        // same way `CaramelTokenizer.encode` does (BOS, pause hints as single ids).
        XCTAssertEqual(
            try tokenizer.encode("Hello world."),
            [1, 21045, 2809, 72])
        XCTAssertEqual(
            try tokenizer.encode("(warm, smiling, cheerful tone)Hi!"),
            [1, 1426, 59341, 2641, 59342, 2192, 9427, 59342, 34438, 2285, 19674, 59347, 24252, 73])
        XCTAssertEqual(
            try tokenizer.encode("Wait, hold on... you actually got the apartment?"),
            [1, 27159, 59342, 4515, 1432, 72, 72, 72, 1449, 4780, 3596, 1358, 17272, 74])
        XCTAssertEqual(
            try tokenizer.encode("I did. <p:500> I, um... I still can't believe it."),
            [1, 1417, 2579, 72, 73443, 1417, 59342, 14527, 72, 72, 72, 1417, 2911, 1571, 59361, 59323, 5842, 1476, 72])
    }

    func testPauseHints() throws {
        let tokenizer = try CaramelTokenizer.bundled()
        let ids = try tokenizer.encode("a<p:200>b<p:900>c")
        XCTAssertTrue(ids.contains(73442))
        XCTAssertTrue(ids.contains(73444))
        XCTAssertFalse(ids.contains(73443))
    }
}

final class CaramelDSPTests: XCTestCase {
    func testWAVHeaderIsPCM24Mono48k() {
        let data = CaramelWAV.pcm24([0, 0.5, -0.5], rate: 48000)
        XCTAssertEqual(data.count, 44 + 9)
        XCTAssertEqual(String(data: data.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: data[8..<12], encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: data[36..<40], encoding: .ascii), "data")
        XCTAssertEqual(data[22], 1) // mono
        XCTAssertEqual(Int(data[24]) | (Int(data[25]) << 8), 48000)
        XCTAssertEqual(data[34], 24)
    }

    func testMasteringNormalisesTowardTarget() {
        // 1 second of a quiet 440 Hz tone: master should raise it and stay under the ceiling.
        let n = 48000
        let input = (0..<n).map { Float(0.05 * sin(2 * Double.pi * 440 * Double($0) / 48000)) }
        let output = CaramelMastering.master(input, rate: 48000)
        XCTAssertEqual(output.count, n)
        let peak = output.map { abs($0) }.max() ?? 0
        XCTAssertLessThanOrEqual(peak, Float(CaramelMastering.ceiling) + 0.001)
        XCTAssertGreaterThan(peak, 0.05)
    }
}

final class LocalReplyTests: XCTestCase {
    private func checkpoint() throws -> URL {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CaramelWeights")
        guard LocalReply.installed(in: directory) else {
            throw XCTSkip("Run ios/scripts/fetch-caramel.sh for optional offline replies")
        }
        return directory
    }

    func testReplyTokenizerMatchesReference() throws {
        let tokenizer = try ReplyTokenizer(directory: checkpoint())
        let line = "How's it going? 42 ☀️"
        let ids = tokenizer.encode(line)
        XCTAssertEqual(ids, [4340, 594, 432, 2087, 30, 220, 19, 17, 25125, 222, 30543])
        XCTAssertEqual(tokenizer.decode(ids), line)
        XCTAssertFalse(tokenizer.encode("<|im_end|>").contains(151645))
    }

    #if os(macOS)
    func testIndependentAnswerWithoutAppleIntelligence() throws {
        let reply = try LocalReply.answer(in: checkpoint(), prompt: "What is the capital of France?", history: [])
        XCTAssertTrue(reply.contains("Paris"))
    }
    #endif
}
