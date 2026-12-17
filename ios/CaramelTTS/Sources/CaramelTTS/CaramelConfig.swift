import Foundation

/// The Caramel-2 `config.json` plus the quantization parameters used by the
/// bundled on-device checkpoint. The Python exporter and the Swift runtime
/// agree on these constants; weights are never committed to the repository.
public struct CaramelConfig: Codable, Sendable, Equatable {
    public struct Backbone: Codable, Sendable, Equatable {
        public let vocab_size: Int
        public let hidden_size: Int
        public let intermediate_size: Int
        public let num_layers: Int
        public let num_heads: Int
        public let num_kv_heads: Int
        public let head_dim: Int
        public let rms_eps: Double
        public let rope_theta: Double
        public let max_pos: Int
        public let rope_orig_max_pos: Int
        public let rope_short_factor: [Double]
        public let rope_long_factor: [Double]
        public let residual_layers: Int
        public let residual_no_rope: Bool
    }

    public struct Stack: Codable, Sendable, Equatable {
        public let hidden_size: Int
        public let intermediate_size: Int
        public let num_layers: Int
        public let num_heads: Int
        public let head_dim: Int
    }

    public let model: String
    public let sample_rate: Int
    public let patch_size: Int
    public let feat_dim: Int
    public let max_length: Int
    public let fsq_dim: Int
    public let fsq_scale: Int
    public let backbone: Backbone
    public let encoder: Stack
    public let flow: Stack
    public let vocoder_rates: [Int]

    // Quantization of the bundled checkpoint (scripts/quantize-caramel.py):
    // every Linear and the token embedding use affine group-wise quantization.
    // Embedding, language/residual backbones and acoustic encoder are 4-bit;
    // the flow estimator is 5-bit, and the small sensitive projections, FSQ
    // bottleneck and stop head are 8-bit. (2/3-bit broke the voice in testing;
    // 4-bit flow occasionally failed; this mix matches BF16 transcripts.)
    public var quantization_group_size: Int { 64 }
    public var backbone_bits: Int { 4 }
    public var embedding_bits: Int { 4 }
    public var encoder_bits: Int { 4 }
    public var flow_bits: Int { 5 }
    public var sensitive_bits: Int { 8 }

    public static func bundled() throws -> CaramelConfig {
        guard let url = Bundle.module.url(forResource: "config", withExtension: "json", subdirectory: "Resources")
            ?? Bundle.module.url(forResource: "config", withExtension: "json")
        else {
            throw CaramelError.missingResource("config.json")
        }
        return try JSONDecoder().decode(CaramelConfig.self, from: Data(contentsOf: url))
    }
}

public enum CaramelError: Error, LocalizedError, Sendable {
    case missingResource(String)
    case missingWeights(String)
    case missingVoice(String)
    case unknownVoice(String)
    case unknownTone(String)
    case textTooLong
    case emptyText
    case invalidAudio
    case cancelled
    case unsupportedPlatform

    public var errorDescription: String? {
        switch self {
        case .missingResource(let name): "Caramel-2 resource missing: \(name)"
        case .missingWeights(let name): "Caramel-2 weight missing: \(name)"
        case .missingVoice(let voice): "Caramel-2 voice not in checkpoint: \(voice)"
        case .unknownVoice(let voice): "Unknown Caramel-2 voice: \(voice)"
        case .unknownTone(let tone): "Unknown Caramel-2 tone: \(tone)"
        case .textTooLong: "The text is too long for Caramel-2."
        case .emptyText: "There is no text to speak."
        case .invalidAudio: "Caramel-2 produced no audio."
        case .cancelled: "Caramel-2 generation was cancelled."
        case .unsupportedPlatform: "Caramel-2's voice runtime needs a physical iPhone."
        }
    }
}

public enum CaramelTone: String, CaseIterable, Sendable {
    case normal
    case thinking
    case happy
    case excited
    case serious
    case shout

    /// Same prompt prefixes as `STYLES` in caramel.py.
    public var prompt: String {
        switch self {
        case .normal: ""
        case .thinking: "thoughtful and warm, speaking clearly with little pauses"
        case .happy: "warm, smiling, cheerful tone"
        case .excited: "joyful, warm and animated, speaking clearly at an easy pace"
        case .serious: "serious, lower pitched, slow and restrained"
        case .shout: "shouting loudly, projecting the voice over a long distance"
        }
    }
}

public enum CaramelVoice: String, CaseIterable, Sendable {
    case female = "caramel-2-female"
    case male = "caramel-2-male"
}
