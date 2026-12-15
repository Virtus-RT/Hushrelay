import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

private struct BridgeNotes: Codable {
    let title: String
    let summary: String
}

private struct BridgeError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

private struct BridgeChapter: Codable {
    let title: String
    let summary: String
    let same_topic: Bool
}

private struct BridgeChapterLines: Codable {
    let lines: [Int]
}

/// Labs › Decisions and next steps: one part of a transcript's outcomes.
private struct BridgeOutcomes: Codable {
    struct Step: Codable {
        let text: String
        let owner: String?
    }

    let decisions: [String]
    let next_steps: [Step]
}

/// One cleaned dictation: plain text out, wrapped so Rust decodes it the way
/// it decodes every other bridge answer.
private struct BridgeText: Codable {
    let text: String
}

/// Distinguishes an oversized prompt so Rust can shorten the excerpt once.
private let contextWindowMarker = "context-window:"
/// A refused or guardrail-blocked transcript, which retrying won't change.
private let refusalMarker = "refused:"

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
private struct GeneratedNotes {
    @Guide(description: "A short, specific meeting title of at most eight words, without dates or the word meeting")
    let title: String
    @Guide(description: "At most two short sentences on what the meeting covered and concluded")
    let summary: String
}

@available(macOS 26.0, *)
@Generable
private struct GeneratedTitle {
    @Guide(description: "A short, specific meeting title of at most eight words, without dates or the word meeting")
    let title: String
}

/// Field order is generation order: the new lines are named on their own
/// before the model compares them with the current chapter.
@available(macOS 26.0, *)
@Generable
private struct GeneratedChapter {
    @Guide(description: "A short name of two to five words for what the new lines are about, lowercase except names, without the word meeting")
    let title: String
    @Guide(description: "One short sentence on what the new lines cover")
    let summary: String
    @Guide(description: "true when the new lines are still about the current chapter, false when the conversation moved to a different topic")
    let sameTopic: Bool
}

/// The same guides as Hushrelay for iPhone's notes, so both write alike.
@available(macOS 26.0, *)
@Generable
private struct GeneratedOutcomes {
    @Guide(description: "Decisions the speakers clearly made, each one short. Empty when there were none.")
    let decisions: [String]
    @Guide(description: "Things someone agreed to do next. Empty when there were none.")
    let nextSteps: [GeneratedStep]
}

@available(macOS 26.0, *)
@Generable
private struct GeneratedStep {
    @Guide(description: "What is to be done, in a short sentence")
    let text: String
    @Guide(description: "The name of the person it falls to, only if the speakers said one. Otherwise an empty string.")
    let owner: String
}

@available(macOS 26.0, *)
@Generable
private struct GeneratedChapterLines {
    @Guide(description: "The L numbers of every line about the chapter after, in order")
    let lines: [Int]
}

@available(macOS 26.0, *)
private func respond<Content: Generable>(
    instructions: String,
    prompt: String,
    generating type: Content.Type,
    maximumResponseTokens: Int
) async throws -> Content {
    let model = SystemLanguageModel(
        useCase: .general,
        guardrails: .permissiveContentTransformations
    )
    let session = LanguageModelSession(model: model, instructions: instructions)
    do {
        return try await session.respond(
            to: prompt,
            generating: type,
            options: GenerationOptions(temperature: 0.2, maximumResponseTokens: maximumResponseTokens)
        ).content
    } catch LanguageModelSession.GenerationError.exceededContextWindowSize(let context) {
        throw BridgeError("\(contextWindowMarker) \(context.debugDescription)")
    } catch LanguageModelSession.GenerationError.refusal(_, let context) {
        throw BridgeError("\(refusalMarker) \(context.debugDescription)")
    } catch LanguageModelSession.GenerationError.guardrailViolation(let context) {
        throw BridgeError("\(refusalMarker) \(context.debugDescription)")
    }
}

/// One plain-text pass: a cleaned or restyled transcript, with no guided
/// structure. The answer is the model's own words, so a caller judges it
/// before using it. `temperature` lets a caller ask for more variation than
/// the cleanup's 0.2.
@available(macOS 26.0, *)
private func respondText(
    instructions: String,
    prompt: String,
    temperature: Double,
    maximumResponseTokens: Int
) async throws -> String {
    let model = SystemLanguageModel(
        useCase: .general,
        guardrails: .permissiveContentTransformations
    )
    let session = LanguageModelSession(model: model, instructions: instructions)
    do {
        return try await session.respond(
            to: prompt,
            options: GenerationOptions(temperature: temperature, maximumResponseTokens: maximumResponseTokens)
        ).content
    } catch LanguageModelSession.GenerationError.exceededContextWindowSize(let context) {
        throw BridgeError("\(contextWindowMarker) \(context.debugDescription)")
    } catch LanguageModelSession.GenerationError.refusal(_, let context) {
        throw BridgeError("\(refusalMarker) \(context.debugDescription)")
    } catch LanguageModelSession.GenerationError.guardrailViolation(let context) {
        throw BridgeError("\(refusalMarker) \(context.debugDescription)")
    }
}

@available(macOS 26.0, *)
private func generate(instructions: String, prompt: String, titleOnly: Bool) async throws -> BridgeNotes {
    let model = SystemLanguageModel(
        useCase: .general,
        guardrails: .permissiveContentTransformations
    )
    let session = LanguageModelSession(model: model, instructions: instructions)
    do {
        if titleOnly {
            let response = try await session.respond(
                to: prompt,
                generating: GeneratedTitle.self,
                options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 60)
            )
            return BridgeNotes(title: response.content.title, summary: "")
        }
        let response = try await session.respond(
            to: prompt,
            generating: GeneratedNotes.self,
            options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 220)
        )
        return BridgeNotes(title: response.content.title, summary: response.content.summary)
    } catch LanguageModelSession.GenerationError.exceededContextWindowSize(let context) {
        throw BridgeError("\(contextWindowMarker) \(context.debugDescription)")
    } catch LanguageModelSession.GenerationError.refusal(_, let context) {
        throw BridgeError("\(refusalMarker) \(context.debugDescription)")
    } catch LanguageModelSession.GenerationError.guardrailViolation(let context) {
        throw BridgeError("\(refusalMarker) \(context.debugDescription)")
    }
}
#endif

private final class BlockingResult<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<Value, Error>?

    func store(_ value: Result<Value, Error>) {
        lock.withLock { self.value = value }
    }

    func take() -> Result<Value, Error> {
        lock.withLock { value! }
    }
}

/// Runs `operation` and waits at most `timeout` for it. Meeting work runs at
/// utility priority; a dictation's pass, which a person waits on to paste,
/// asks for `.userInitiated`.
private func blocking<Value: Sendable>(
    timeout: TimeInterval,
    priority: TaskPriority = .utility,
    _ operation: @escaping @Sendable () async throws -> Value
) -> Result<Value, Error> {
    let semaphore = DispatchSemaphore(value: 0)
    let result = BlockingResult<Value>()
    let task = Task.detached(priority: priority) {
        do {
            result.store(.success(try await operation()))
        } catch {
            result.store(.failure(error))
        }
        semaphore.signal()
    }
    guard semaphore.wait(timeout: .now() + timeout) == .success else {
        task.cancel()
        return .failure(BridgeError("Apple Intelligence timed out."))
    }
    return result.take()
}

private func writeError(
    _ error: Error,
    to destination: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) {
    destination?.pointee = strdup(
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    )
}

/// 0 available, 1 device not eligible, 2 Apple Intelligence off,
/// 3 model not ready, 4 unsupported macOS, 5 unknown reason.
@_cdecl("hushrelay_apple_intelligence_availability")
public func hushrelayAppleIntelligenceAvailability() -> Int32 {
    #if canImport(FoundationModels)
    guard #available(macOS 26.0, *) else { return 4 }
    switch SystemLanguageModel.default.availability {
    case .available:
        return 0
    case .unavailable(.deviceNotEligible):
        return 1
    case .unavailable(.appleIntelligenceNotEnabled):
        return 2
    case .unavailable(.modelNotReady):
        return 3
    case .unavailable:
        return 5
    }
    #else
    return 4
    #endif
}

@_cdecl("hushrelay_apple_intelligence_context_size")
public func hushrelayAppleIntelligenceContextSize() -> Int {
    #if canImport(FoundationModels)
    // `contextSize` arrived with the macOS 26.4 SDK (Swift 6.3). An older
    // Xcode then builds without it and reports no context size, and the Rust
    // excerpt budget falls back to the on-device model's documented
    // 4,096-token window (`meeting/notes.rs`'s `FALLBACK_CONTEXT_TOKENS`), so
    // notes still work.
    #if compiler(>=6.3)
    guard #available(macOS 26.0, *) else { return 0 }
    return SystemLanguageModel.default.contextSize
    #else
    return 0
    #endif
    #else
    return 0
    #endif
}

@_cdecl("hushrelay_apple_intelligence_notes")
public func hushrelayAppleIntelligenceNotes(
    _ instructions: UnsafePointer<CChar>?,
    _ prompt: UnsafePointer<CChar>?,
    _ titleOnly: Bool,
    _ timeoutMs: UInt64,
    _ errorOutput: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> UnsafeMutablePointer<CChar>? {
    #if canImport(FoundationModels)
    guard #available(macOS 26.0, *), let instructions, let prompt else {
        writeError(BridgeError("Apple Intelligence requires macOS 26."), to: errorOutput)
        return nil
    }
    let instructionText = String(cString: instructions)
    let promptText = String(cString: prompt)
    let result = blocking(timeout: TimeInterval(timeoutMs) / 1_000) {
        try await generate(instructions: instructionText, prompt: promptText, titleOnly: titleOnly)
    }
    switch result {
    case .success(let notes):
        do {
            let data = try JSONEncoder().encode(notes)
            return strdup(String(decoding: data, as: UTF8.self))
        } catch {
            writeError(error, to: errorOutput)
            return nil
        }
    case .failure(let failure):
        writeError(failure, to: errorOutput)
        return nil
    }
    #else
    writeError(BridgeError("Apple Intelligence requires macOS 26."), to: errorOutput)
    return nil
    #endif
}

/// Runs one guided generation and returns its JSON, or nil with `errorOutput` set.
private func bridgeCall<Value: Encodable & Sendable>(
    _ instructions: UnsafePointer<CChar>?,
    _ prompt: UnsafePointer<CChar>?,
    _ timeoutMs: UInt64,
    _ errorOutput: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?,
    priority: TaskPriority = .utility,
    _ operation: @escaping @Sendable (String, String) async throws -> Value
) -> UnsafeMutablePointer<CChar>? {
    guard let instructions, let prompt else {
        writeError(BridgeError("Apple Intelligence requires macOS 26."), to: errorOutput)
        return nil
    }
    let instructionText = String(cString: instructions)
    let promptText = String(cString: prompt)
    let result = blocking(timeout: TimeInterval(timeoutMs) / 1_000, priority: priority) {
        try await operation(instructionText, promptText)
    }
    switch result {
    case .success(let value):
        do {
            let data = try JSONEncoder().encode(value)
            return strdup(String(decoding: data, as: UTF8.self))
        } catch {
            writeError(error, to: errorOutput)
            return nil
        }
    case .failure(let failure):
        writeError(failure, to: errorOutput)
        return nil
    }
}

@_cdecl("hushrelay_apple_intelligence_chapter")
public func hushrelayAppleIntelligenceChapter(
    _ instructions: UnsafePointer<CChar>?,
    _ prompt: UnsafePointer<CChar>?,
    _ timeoutMs: UInt64,
    _ errorOutput: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> UnsafeMutablePointer<CChar>? {
    #if canImport(FoundationModels)
    guard #available(macOS 26.0, *) else {
        writeError(BridgeError("Apple Intelligence requires macOS 26."), to: errorOutput)
        return nil
    }
    return bridgeCall(instructions, prompt, timeoutMs, errorOutput) { instructions, prompt in
        let chapter = try await respond(
            instructions: instructions,
            prompt: prompt,
            generating: GeneratedChapter.self,
            maximumResponseTokens: 120
        )
        return BridgeChapter(
            title: chapter.title,
            summary: chapter.summary,
            same_topic: chapter.sameTopic
        )
    }
    #else
    writeError(BridgeError("Apple Intelligence requires macOS 26."), to: errorOutput)
    return nil
    #endif
}

@_cdecl("hushrelay_apple_intelligence_outcomes")
public func hushrelayAppleIntelligenceOutcomes(
    _ instructions: UnsafePointer<CChar>?,
    _ prompt: UnsafePointer<CChar>?,
    _ timeoutMs: UInt64,
    _ errorOutput: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> UnsafeMutablePointer<CChar>? {
    #if canImport(FoundationModels)
    guard #available(macOS 26.0, *) else {
        writeError(BridgeError("Apple Intelligence requires macOS 26."), to: errorOutput)
        return nil
    }
    return bridgeCall(instructions, prompt, timeoutMs, errorOutput) { instructions, prompt in
        let outcomes = try await respond(
            instructions: instructions,
            prompt: prompt,
            generating: GeneratedOutcomes.self,
            maximumResponseTokens: 600
        )
        return BridgeOutcomes(
            decisions: outcomes.decisions,
            next_steps: outcomes.nextSteps.map {
                BridgeOutcomes.Step(text: $0.text, owner: $0.owner.isEmpty ? nil : $0.owner)
            }
        )
    }
    #else
    writeError(BridgeError("Apple Intelligence requires macOS 26."), to: errorOutput)
    return nil
    #endif
}

@_cdecl("hushrelay_apple_intelligence_chapter_lines")
public func hushrelayAppleIntelligenceChapterLines(
    _ instructions: UnsafePointer<CChar>?,
    _ prompt: UnsafePointer<CChar>?,
    _ timeoutMs: UInt64,
    _ errorOutput: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> UnsafeMutablePointer<CChar>? {
    #if canImport(FoundationModels)
    guard #available(macOS 26.0, *) else {
        writeError(BridgeError("Apple Intelligence requires macOS 26."), to: errorOutput)
        return nil
    }
    return bridgeCall(instructions, prompt, timeoutMs, errorOutput) { instructions, prompt in
        let lines = try await respond(
            instructions: instructions,
            prompt: prompt,
            generating: GeneratedChapterLines.self,
            maximumResponseTokens: 240
        )
        return BridgeChapterLines(lines: lines.lines)
    }
    #else
    writeError(BridgeError("Apple Intelligence requires macOS 26."), to: errorOutput)
    return nil
    #endif
}

@_cdecl("hushrelay_apple_intelligence_text")
public func hushrelayAppleIntelligenceText(
    _ instructions: UnsafePointer<CChar>?,
    _ prompt: UnsafePointer<CChar>?,
    _ temperature: Double,
    _ timeoutMs: UInt64,
    _ errorOutput: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> UnsafeMutablePointer<CChar>? {
    #if canImport(FoundationModels)
    guard #available(macOS 26.0, *) else {
        writeError(BridgeError("Apple Intelligence requires macOS 26."), to: errorOutput)
        return nil
    }
    // Only dictation asks for plain text, and the person is waiting to paste.
    return bridgeCall(
        instructions, prompt, timeoutMs, errorOutput, priority: .userInitiated
    ) { instructions, prompt in
        let text = try await respondText(
            instructions: instructions,
            prompt: prompt,
            temperature: temperature,
            maximumResponseTokens: 1024
        )
        return BridgeText(text: text)
    }
    #else
    writeError(BridgeError("Apple Intelligence requires macOS 26."), to: errorOutput)
    return nil
    #endif
}

/// How long a prewarmed session is kept. The system unloads the model about
/// six seconds after its last use, so Rust prewarms again every five seconds
/// while a dictation records; each session lives just long enough to overlap
/// the next and is then released.
private let prewarmHoldNanoseconds: UInt64 = 6_000_000_000

/// Asks the system to load the on-device model, and cache `instructions`, in
/// the background, so the pass after a dictation finds it ready. Returns at
/// once; does nothing before macOS 26 or without FoundationModels.
@_cdecl("hushrelay_apple_intelligence_prewarm")
public func hushrelayAppleIntelligencePrewarm(_ instructions: UnsafePointer<CChar>?) {
    #if canImport(FoundationModels)
    guard #available(macOS 26.0, *), let instructions else { return }
    let instructionText = String(cString: instructions)
    Task.detached(priority: .userInitiated) {
        let session = LanguageModelSession(
            model: SystemLanguageModel(
                useCase: .general,
                guardrails: .permissiveContentTransformations
            ),
            instructions: instructionText
        )
        session.prewarm()
        try? await Task.sleep(nanoseconds: prewarmHoldNanoseconds)
        withExtendedLifetime(session) {}
    }
    #endif
}

// MARK: Chat with a meeting

/// A tool call back into Rust, which owns the meeting's lines, their search and
/// the question's reading budget: kind 0 searches `words`, kind 1 reads lines
/// `from` to `to`. Rust returns a string Swift hands back to `free`.
public typealias HushrelayChatTool = @convention(c) (
    UnsafeRawPointer?, Int32, UnsafePointer<CChar>?, Int64, Int64
) -> UnsafeMutablePointer<CChar>?
public typealias HushrelayChatFree = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void
public typealias HushrelayChatRelease = @convention(c) (UnsafeRawPointer?) -> Void

/// Rust's reader for one question. Released when the last tool and the
/// session are gone, which may be after a timeout has returned to Rust.
private final class ChatReader: @unchecked Sendable {
    let context: UnsafeRawPointer?
    let tool: HushrelayChatTool
    let free: HushrelayChatFree
    let release: HushrelayChatRelease

    init(context: UnsafeRawPointer?, tool: HushrelayChatTool, free: HushrelayChatFree, release: HushrelayChatRelease) {
        self.context = context
        self.tool = tool
        self.free = free
        self.release = release
    }

    deinit { release(context) }

    func call(_ kind: Int32, words: String = "", from: Int = 0, to: Int = 0) -> String {
        let answer = words.withCString { tool(context, kind, $0, Int64(from), Int64(to)) }
        defer { free(answer) }
        return answer.map { String(cString: $0) } ?? ""
    }
}

private struct BridgeChatSentence: Codable {
    let text: String
    let lines: [Int]
}

private struct BridgeChatAnswer: Codable {
    let sentences: [BridgeChatSentence]
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
private struct GeneratedChatAnswer {
    @Guide(description: "The answer in a few short sentences. Empty when the transcript doesn't answer the question.")
    let sentences: [GeneratedChatSentence]
}

@available(macOS 26.0, *)
@Generable
private struct GeneratedChatSentence {
    @Guide(description: "One sentence of the answer")
    let text: String
    @Guide(description: "The L numbers of the transcript lines that say it")
    let lines: [Int]
}

@available(macOS 26.0, *)
private struct SearchMeetingTool: Tool {
    let name = "searchMeeting"
    let description = "Finds the meeting's lines that use some words. Returns each line as its L number, [mm:ss], speaker and text."
    let reader: ChatReader

    @Generable
    struct Arguments {
        @Guide(description: "A few words to look for, in the language of the transcript")
        let words: String
    }

    func call(arguments: Arguments) async throws -> String {
        reader.call(0, words: arguments.words)
    }
}

@available(macOS 26.0, *)
private struct ReadLinesTool: Tool {
    let name = "readLines"
    let description = "Reads the meeting's lines from one L number to another, in order."
    let reader: ChatReader

    @Generable
    struct Arguments {
        @Guide(description: "The L number of the first line to read")
        let from: Int
        @Guide(description: "The L number of the last line to read")
        let to: Int
    }

    func call(arguments: Arguments) async throws -> String {
        reader.call(1, from: arguments.from, to: arguments.to)
    }
}

@available(macOS 26.0, *)
private func respondChat(instructions: String, prompt: String, reader: ChatReader) async throws -> BridgeChatAnswer {
    let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
    let session = LanguageModelSession(
        model: model,
        tools: [SearchMeetingTool(reader: reader), ReadLinesTool(reader: reader)],
        instructions: instructions
    )
    do {
        let answer = try await session.respond(
            to: prompt,
            generating: GeneratedChatAnswer.self,
            options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 600)
        ).content
        return BridgeChatAnswer(sentences: answer.sentences.map { BridgeChatSentence(text: $0.text, lines: $0.lines) })
    } catch LanguageModelSession.GenerationError.exceededContextWindowSize(let context) {
        throw BridgeError("\(contextWindowMarker) \(context.debugDescription)")
    } catch LanguageModelSession.GenerationError.refusal(_, let context) {
        throw BridgeError("\(refusalMarker) \(context.debugDescription)")
    } catch LanguageModelSession.GenerationError.guardrailViolation(let context) {
        throw BridgeError("\(refusalMarker) \(context.debugDescription)")
    }
}
#endif

/// One question about one meeting, with the two tools calling back into Rust.
/// `release` runs once Swift holds no tool or session that could call `tool`,
/// even when the answer timed out first.
@_cdecl("hushrelay_apple_intelligence_chat")
public func hushrelayAppleIntelligenceChat(
    _ instructions: UnsafePointer<CChar>?,
    _ prompt: UnsafePointer<CChar>?,
    _ context: UnsafeRawPointer?,
    _ tool: HushrelayChatTool,
    _ free: HushrelayChatFree,
    _ release: HushrelayChatRelease,
    _ timeoutMs: UInt64,
    _ errorOutput: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> UnsafeMutablePointer<CChar>? {
    let reader = ChatReader(context: context, tool: tool, free: free, release: release)
    #if canImport(FoundationModels)
    guard #available(macOS 26.0, *) else {
        writeError(BridgeError("Apple Intelligence requires macOS 26."), to: errorOutput)
        return nil
    }
    return bridgeCall(instructions, prompt, timeoutMs, errorOutput) { instructions, prompt in
        try await respondChat(instructions: instructions, prompt: prompt, reader: reader)
    }
    #else
    _ = reader
    writeError(BridgeError("Apple Intelligence requires macOS 26."), to: errorOutput)
    return nil
    #endif
}

/// 0 when the model may run, 1 while this Mac is hot (serious or critical),
/// 2 in Low Power Mode.
@_cdecl("hushrelay_apple_intelligence_pressure")
public func hushrelayAppleIntelligencePressure() -> Int32 {
    let info = ProcessInfo.processInfo
    if info.thermalState == .serious || info.thermalState == .critical { return 1 }
    if info.isLowPowerModeEnabled { return 2 }
    return 0
}

/// Whether the on-device model writes in `language` (BCP 47); true when the
/// language is unknown or the SDK can't say.
@_cdecl("hushrelay_apple_intelligence_supports_language")
public func hushrelayAppleIntelligenceSupportsLanguage(_ language: UnsafePointer<CChar>?) -> Bool {
    #if canImport(FoundationModels)
    guard #available(macOS 26.0, *), let language else { return true }
    return SystemLanguageModel.default.supportsLocale(Locale(identifier: String(cString: language)))
    #else
    return true
    #endif
}

@_cdecl("hushrelay_apple_intelligence_free_string")
public func hushrelayAppleIntelligenceFreeString(_ string: UnsafeMutablePointer<CChar>?) {
    free(string)
}
