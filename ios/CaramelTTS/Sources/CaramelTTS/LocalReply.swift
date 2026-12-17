import Foundation
import MLX

/// Byte-level BPE for the pinned Qwen2.5 vocabulary. Special tokens are
/// inserted only by the chat template, never parsed from a person's words.
struct ReplyTokenizer {
    private struct Pair: Hashable { let left, right: Int32 }
    private var merges: [Pair: (rank: Int, token: Int32)] = [:]
    private var single = [Int32](repeating: -1, count: 256)
    private var bytes = [[UInt8]]()
    private let split = try! NSRegularExpression(
        pattern: #"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+"#)

    init(directory: URL) throws {
        let data = try Data(contentsOf: directory.appendingPathComponent("replies.bpe"))
        let invalid = CaramelError.missingResource("replies.bpe")
        var offset = 0
        func read<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            let size = MemoryLayout<T>.size
            guard offset + size <= data.count else { throw invalid }
            defer { offset += size }
            return data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: type)) }
        }
        let count = Int(try read(UInt32.self))
        let pairs = Int(try read(UInt32.self))
        guard count == 151643, pairs <= count else { throw invalid }
        bytes.reserveCapacity(count)
        for index in 0..<count {
            let length = Int(try read(UInt16.self))
            guard offset + length <= data.count else { throw invalid }
            if length == 1 { single[Int(data[offset])] = Int32(index) }
            bytes.append(Array(data[offset..<(offset + length)]))
            offset += length
        }
        guard !single.contains(-1) else { throw invalid }
        merges.reserveCapacity(pairs)
        for rank in 0..<pairs {
            let pair = Pair(left: try read(Int32.self), right: try read(Int32.self))
            let token = try read(Int32.self)
            guard token >= 0, token < count else { throw invalid }
            merges[pair] = (rank, token)
        }
    }

    func encode(_ text: String) -> [Int32] {
        var result = [Int32]()
        let input = text as NSString
        for match in split.matches(in: text, range: NSRange(location: 0, length: input.length)) {
            var ids = input.substring(with: match.range).utf8.map { single[Int($0)] }
            while ids.count > 1 {
                var rank = Int.max
                var index = 0
                var token: Int32 = 0
                for i in 1..<ids.count {
                    if let merge = merges[Pair(left: ids[i-1], right: ids[i])], merge.rank < rank {
                        (rank, index, token) = (merge.rank, i, merge.token)
                    }
                }
                guard rank != Int.max else { break }
                ids[index-1] = token
                ids.remove(at: index)
            }
            result += ids
        }
        return result
    }

    func decode(_ ids: [Int32]) -> String {
        String(decoding: ids.flatMap { bytes[Int($0)] }, as: UTF8.self)
    }
}

/// Qwen2.5-0.5B-Instruct, affine 4-bit, group size 64. The checkpoint stays
/// in the app bundle. No model downloads or network calls happen at runtime.
public enum LocalReply {
    public static func installed(in directory: URL) -> Bool {
        ["replies.bpe", "replies.safetensors"].allSatisfy {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
    }

    public static func answer(in directory: URL, prompt: String, history: [(String, String)]) throws -> String {
        #if targetEnvironment(simulator)
        throw CaramelError.unsupportedPlatform
        #else
        CaramelEngine.inferenceLock.lock()
        defer {
            Memory.clearCache()
            CaramelEngine.inferenceLock.unlock()
        }
        Memory.cacheLimit = 64 * 1024 * 1024
        try Task.checkCancellation()
        let tokenizer = try ReplyTokenizer(directory: directory)
        func turn(_ role: String, _ text: String) -> [Int32] {
            [151644] + tokenizer.encode(role + "\n" + text) + [151645, 198]
        }
        var ids = turn("system", "You are Hushrelay, a helpful voice assistant. Answer in one short spoken English sentence. No lists or markdown.")
        for (question, reply) in history.suffix(2) {
            ids += turn("user", String(question.prefix(256)))
            ids += turn("assistant", String(reply.prefix(256)))
        }
        guard prompt.count <= 1024 else { throw CaramelError.textTooLong }
        ids += turn("user", prompt)
        ids += [151644, 77091, 198]
        guard ids.count <= 1536 else { throw CaramelError.textTooLong }
        let weights = try loadArrays(url: directory.appendingPathComponent("replies.safetensors"))
        let embedding = try QEmbedding(weights, "model.embed_tokens", bits: 4, groupSize: 64)
        let head = try QLinear(weights, "model.embed_tokens", bits: 4, groupSize: 64)
        guard embedding.weight.shape == [151936, 112] else { throw CaramelError.missingWeights("replies") }
        var keys = [MLXArray](), values = [MLXArray]()
        var generated = [Int32]()
        var offset = 0
        for _ in 0..<64 {
            try Task.checkCancellation()
            let n = ids.count
            var x = embedding(MLXArray(ids).reshaped([1, n]))
            func norm(_ x: MLXArray, _ name: String) throws -> MLXArray {
                guard let weight = weights[name + ".weight"] else { throw CaramelError.missingWeights(name) }
                return MLXFast.rmsNorm(x, weight: weight, eps: 1e-6)
            }
            for i in 0..<24 {
                let prefix = "model.layers.\(i)."
                func linear(_ name: String, _ input: MLXArray) throws -> MLXArray {
                    try QLinear(weights, prefix + name, bits: 4, groupSize: 64)(input)
                }
                let h = try norm(x, prefix + "input_layernorm")
                func project(_ name: String, heads: Int) throws -> MLXArray {
                    try linear("self_attn." + name + "_proj", h)
                        .reshaped([1, n, heads, 64]).transposed(0, 2, 1, 3)
                }
                func rotate(_ z: MLXArray) -> MLXArray {
                    MLXFast.RoPE(z, dimensions: 64, traditional: false, base: 1_000_000, scale: 1, offset: offset)
                }
                let q = try rotate(project("q", heads: 14))
                let k = try rotate(project("k", heads: 2))
                let v = try project("v", heads: 2)
                if offset == 0 {
                    keys.append(k)
                    values.append(v)
                } else {
                    keys[i] = concatenated([keys[i], k], axis: 2)
                    values[i] = concatenated([values[i], v], axis: 2)
                }
                let attention = MLXFast.scaledDotProductAttention(
                    queries: q, keys: keys[i], values: values[i], scale: 0.125,
                    mask: n > 1 ? .causal : .none)
                x = try x + linear("self_attn.o_proj", attention.transposed(0, 2, 1, 3).reshaped([1, n, 896]))
                let y = try norm(x, prefix + "post_attention_layernorm")
                let gate = try linear("mlp.gate_proj", y)
                x = try x + linear("mlp.down_proj", gate * sigmoid(gate) * linear("mlp.up_proj", y))
            }
            let last = try norm(x[0, n - 1].reshaped([1, 896]), "model.norm")
            let next = argMax(head(last)).item(Int32.self)
            guard next >= 0, next < 151643 else { break }
            generated.append(next)
            let text = tokenizer.decode(generated)
            if text.contains("\n") || (text.count > 15 && ".!?".contains(text.last ?? " ")) { break }
            offset += n
            ids = [next]
        }
        return tokenizer.decode(generated).trimmingCharacters(in: .whitespacesAndNewlines)
        #endif
    }
}
