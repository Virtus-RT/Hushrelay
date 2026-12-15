import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Whether this iPhone can chat about a meeting: Apple's on-device model, in the meeting's language.
/// Without it chat is hidden and says why; there is no other model and no route off this iPhone.
nonisolated enum MeetingChatAvailability {
    static func model(language: String?) -> (any MeetingChatAnswering)? {
        guard MeetingSummaryAvailability.unavailableReason(language: language) == nil else { return nil }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) { return AppleMeetingChat() }
        #endif
        return nil
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
struct AppleChatAnswer {
    @Guide(description: "The answer in a few short sentences. Empty when the transcript doesn't answer the question.")
    var sentences: [AppleChatSentence]
}

@available(iOS 26.0, *)
@Generable
struct AppleChatSentence {
    @Guide(description: "One sentence of the answer")
    var text: String
    @Guide(description: "The L numbers of the transcript lines that say it")
    var lines: [Int]
}

/// Finds lines by their words, within the question's reading budget.
@available(iOS 26.0, *)
nonisolated struct MeetingSearchTool: Tool {
    let name = "searchMeeting"
    let description = "Finds the meeting's lines that use some words. Returns each line as its L number, [mm:ss], speaker and text."
    let reader: MeetingChatReader

    @Generable
    struct Arguments {
        @Guide(description: "A few words to look for, in the language of the transcript")
        var words: String
    }

    func call(arguments: Arguments) async throws -> String {
        reader.search(arguments.words)
    }
}

/// Reads a stretch of lines by number, within the question's reading budget.
@available(iOS 26.0, *)
nonisolated struct MeetingReadTool: Tool {
    let name = "readLines"
    let description = "Reads the meeting's lines from one L number to another, in order."
    let reader: MeetingChatReader

    @Generable
    struct Arguments {
        @Guide(description: "The L number of the first line to read")
        var from: Int
        @Guide(description: "The L number of the last line to read")
        var to: Int
    }

    func call(arguments: Arguments) async throws -> String {
        reader.read(from: arguments.from, to: arguments.to)
    }
}

/// `MeetingChatAnswering` with Apple's on-device model: a fresh session for each question, so nothing
/// carries over and nothing is kept, with the two tools reading through the question's budget.
@available(iOS 26.0, *)
nonisolated struct AppleMeetingChat: MeetingChatAnswering {
    private var model: SystemLanguageModel {
        SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
    }

    func contextSize() async -> Int { model.contextSize }

    func tokens(in text: String) async -> Int {
        if #available(iOS 26.4, *), let counted = try? await model.tokenCount(for: text) { return counted }
        return MeetingTokenEstimate.tokens(in: text)
    }

    func answer(instructions: String, prompt: String, reader: MeetingChatReader) async throws -> [MeetingChatClaim] {
        let session = LanguageModelSession(
            model: model,
            tools: [MeetingSearchTool(reader: reader), MeetingReadTool(reader: reader)],
            instructions: instructions
        )
        do {
            let answer = try await session.respond(
                to: prompt,
                generating: AppleChatAnswer.self,
                options: GenerationOptions(temperature: 0.2, maximumResponseTokens: MeetingChatBudget.answerTokens)
            ).content
            return answer.sentences.map { MeetingChatClaim(text: $0.text, lines: $0.lines) }
        } catch {
            throw AppleMeetingNotes.meetingError(error)
        }
    }
}
#endif
