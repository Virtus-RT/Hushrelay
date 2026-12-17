import Foundation

/// Swift port of `CaramelTokenizer` + the SentencePiece-style BPE tokenizer
/// shipped in Caramel-2's `tokenizer.json`. Matches the Python token ids for
/// English text, punctuation, emoji and the `<p:...>` pause hints.
public final class CaramelTokenizer: @unchecked Sendable {
    public static let bosID: Int32 = 1
    public static let audioStartID: Int32 = 101
    private static let pauseTokens: [(String, Int32)] = [
        ("<p:200>", 73442),
        ("<p:500>", 73443),
        ("<p:900>", 73444),
    ]

    private let vocab: [String: Int32]
    private let ranks: [String: Int]
    private let pauseRegex: NSRegularExpression

    public init(url: URL) throws {
        struct File: Decodable {
            struct Model: Decodable {
                let vocab: [String: Int]
                let merges: [String]
            }
            let model: Model
        }
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        var vocab: [String: Int32] = [:]
        vocab.reserveCapacity(file.model.vocab.count)
        for (token, id) in file.model.vocab {
            vocab[token] = Int32(id)
        }
        var ranks: [String: Int] = [:]
        ranks.reserveCapacity(file.model.merges.count)
        for (rank, merge) in file.model.merges.enumerated() {
            if let space = merge.firstIndex(of: " ") {
                let left = String(merge[..<space])
                let right = String(merge[merge.index(after: space)...])
                ranks[left + "\u{0}" + right] = rank
            }
        }
        self.vocab = vocab
        self.ranks = ranks
        self.pauseRegex = try NSRegularExpression(pattern: "(<p:200>|<p:500>|<p:900>)")
    }

    public static func bundled() throws -> CaramelTokenizer {
        guard let url = Bundle.module.url(forResource: "tokenizer", withExtension: "json", subdirectory: "Resources")
            ?? Bundle.module.url(forResource: "tokenizer", withExtension: "json")
        else {
            throw CaramelError.missingResource("tokenizer.json")
        }
        return try CaramelTokenizer(url: url)
    }

    public func encode(_ text: String) throws -> [Int32] {
        let collapsed = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { throw CaramelError.emptyText }

        let ns = collapsed as NSString
        let matches = pauseRegex.matches(in: collapsed, range: NSRange(location: 0, length: ns.length))
        var ids: [Int32] = [Self.bosID]
        var cursor = 0
        for match in matches {
            let before = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            ids.append(contentsOf: encodeChunk(before))
            let pause = ns.substring(with: match.range)
            if let token = Self.pauseTokens.first(where: { $0.0 == pause }) {
                ids.append(token.1)
            }
            cursor = match.range.location + match.range.length
        }
        let tail = ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        ids.append(contentsOf: encodeChunk(tail))
        return ids
    }

    private func encodeChunk(_ raw: String) -> [Int32] {
        let chunk = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chunk.isEmpty else { return [] }
        let normalized = "▁" + chunk.replacingOccurrences(of: " ", with: "▁")
        var symbols: [String] = []
        symbols.reserveCapacity(normalized.unicodeScalars.count)
        for scalar in normalized.unicodeScalars {
            let piece = String(scalar)
            if vocab[piece] != nil {
                symbols.append(piece)
            } else {
                // Byte-fallback, as the SentencePiece model does for unknown characters.
                for byte in piece.utf8 {
                    symbols.append(String(format: "<0x%02X>", byte))
                }
            }
        }
        guard symbols.count > 1 else { return symbols.compactMap { vocab[$0] } }

        while symbols.count > 1 {
            var bestRank = Int.max
            var bestIndex = -1
            for index in 0..<(symbols.count - 1) {
                if let rank = ranks[symbols[index] + "\u{0}" + symbols[index + 1]], rank < bestRank {
                    bestRank = rank
                    bestIndex = index
                }
            }
            guard bestIndex >= 0 else { break }
            let merged = symbols[bestIndex] + symbols[bestIndex + 1]
            var next: [String] = []
            next.reserveCapacity(symbols.count)
            var index = 0
            while index < symbols.count {
                if index + 1 < symbols.count,
                   ranks[symbols[index] + "\u{0}" + symbols[index + 1]] == bestRank {
                    next.append(symbols[index] + symbols[index + 1])
                    index += 2
                } else {
                    next.append(symbols[index])
                    index += 1
                }
            }
            _ = merged
            symbols = next
        }
        return symbols.compactMap { vocab[$0] ?? vocab["<unk>"] }
    }
}
