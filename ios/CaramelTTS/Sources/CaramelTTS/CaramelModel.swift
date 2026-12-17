import Darwin
import Foundation
import MLX
import MLXFast
import MLXNN
import MLXRandom

/// Affine group-quantized linear layer, loaded from MLX's
/// `weight` (U32) / `scales` (BF16) / `biases` (BF16) safetensors triple.
struct QLinear {
    let weight: MLXArray
    let scales: MLXArray
    let biases: MLXArray
    let bias: MLXArray?
    let groupSize: Int
    let bits: Int

    init(_ weights: [String: MLXArray], _ prefix: String, bits: Int, groupSize: Int) throws {
        guard let weight = weights[prefix + ".weight"],
              let scales = weights[prefix + ".scales"],
              let biases = weights[prefix + ".biases"]
        else { throw CaramelError.missingWeights(prefix) }
        self.weight = weight
        self.scales = scales
        self.biases = biases
        self.bias = weights[prefix + ".bias"]
        self.groupSize = groupSize
        self.bits = bits
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        var out = quantizedMM(
            x, weight, scales: scales, biases: biases,
            transpose: true, groupSize: groupSize, bits: bits, mode: .affine)
        if let bias { out = out + bias }
        return out
    }
}

/// Group-quantized token embedding lookup (dequantize only the rows we use).
struct QEmbedding {
    let weight: MLXArray
    let scales: MLXArray
    let biases: MLXArray
    let groupSize: Int
    let bits: Int

    init(_ weights: [String: MLXArray], _ prefix: String, bits: Int, groupSize: Int) throws {
        guard let weight = weights[prefix + ".weight"],
              let scales = weights[prefix + ".scales"],
              let biases = weights[prefix + ".biases"]
        else { throw CaramelError.missingWeights(prefix) }
        self.weight = weight
        self.scales = scales
        self.biases = biases
        self.groupSize = groupSize
        self.bits = bits
    }

    func callAsFunction(_ ids: MLXArray) -> MLXArray {
        let shape = ids.shape
        let flat = ids.flattened()
        let out = dequantized(
            weight[flat], scales: scales[flat], biases: biases[flat],
            groupSize: groupSize, bits: bits, mode: .affine)
        return out.reshaped(shape + [out.dim(-1)])
    }
}

struct CaramelLinear {
    let q: QLinear

    init(_ weights: [String: MLXArray], _ prefix: String, bits: Int, groupSize: Int) throws {
        q = try QLinear(weights, prefix, bits: bits, groupSize: groupSize)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray { q(x) }
}

/// RMSNorm matching `nn.RMSNorm` (weight multiplied after normalising).
struct CaramelRMSNorm {
    let weight: MLXArray
    let eps: Float

    init(_ weights: [String: MLXArray], _ prefix: String, eps: Float) throws {
        guard let weight = weights[prefix + ".weight"] else {
            throw CaramelError.missingWeights(prefix)
        }
        self.weight = weight
        self.eps = eps
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        MLXFast.rmsNorm(x, weight: weight, eps: eps)
    }
}

struct CaramelRotary {
    let cos: MLXArray
    let sin: MLXArray
    let headDim: Int

    init(headDim: Int, theta: Double, maxPos: Int, origMaxPos: Int,
         shortFactor: [Double], longFactor: [Double], cacheLen: Int) {
        let half = headDim / 2
        let scale = Double(maxPos) / Double(origMaxPos)
        let factor = Float(sqrt(1.0 + log(scale) / log(Double(origMaxPos))))
        let factors = maxPos > origMaxPos ? longFactor : shortFactor
        var invFreq = [Float](repeating: 0, count: half)
        for i in 0..<half {
            invFreq[i] = Float(1.0 / pow(theta, Double(2 * i) / Double(headDim)))
        }
        var cosValues = [Float](repeating: 0, count: cacheLen * headDim)
        var sinValues = [Float](repeating: 0, count: cacheLen * headDim)
        for pos in 0..<cacheLen {
            for j in 0..<half {
                let frequency = Float(pos) / Float(factors[j]) * invFreq[j]
                let c = Darwin.cos(frequency) * factor
                let s = Darwin.sin(frequency) * factor
                cosValues[pos * headDim + j] = c
                cosValues[pos * headDim + half + j] = c
                sinValues[pos * headDim + j] = s
                sinValues[pos * headDim + half + j] = s
            }
        }
        self.cos = MLXArray(cosValues, [cacheLen, headDim]).asType(.float32)
        self.sin = MLXArray(sinValues, [cacheLen, headDim]).asType(.float32)
        self.headDim = headDim
    }

    func slice(length: Int, offset: Int) -> (MLXArray, MLXArray) {
        (cos[offset..<(offset + length), 0...], sin[offset..<(offset + length), 0...])
    }

    func at(_ pos: Int) -> (MLXArray, MLXArray) {
        let c = cos[pos..<(pos + 1), 0...].reshaped([1, 1, 1, headDim])
        let s = sin[pos..<(pos + 1), 0...].reshaped([1, 1, 1, headDim])
        return (c, s)
    }
}

@inline(__always)
private func rotateHalf(_ x: MLXArray) -> MLXArray {
    let parts = x.split(parts: 2, axis: -1)
    return concatenated([-parts[1], parts[0]], axis: -1)
}

@inline(__always)
private func applyRope(_ q: MLXArray, _ k: MLXArray, _ cos: MLXArray, _ sin: MLXArray) -> (MLXArray, MLXArray) {
    let dtype = q.dtype
    let qf = q.asType(.float32)
    let kf = k.asType(.float32)
    let qr = (qf * cos + rotateHalf(qf) * sin).asType(dtype)
    let kr = (kf * cos + rotateHalf(kf) * sin).asType(dtype)
    return (qr, kr)
}

struct CaramelAttention {
    let heads: Int
    let kvHeads: Int
    let headDim: Int
    let qDim: Int
    let kvDim: Int
    let scale: Float
    let qkvProj: CaramelLinear
    let oProj: CaramelLinear

    init(_ weights: [String: MLXArray], _ prefix: String, heads: Int, kvHeads: Int,
         headDim: Int, bits: Int, groupSize: Int) throws {
        self.heads = heads
        self.kvHeads = kvHeads
        self.headDim = headDim
        self.qDim = heads * headDim
        self.kvDim = kvHeads * headDim
        self.scale = pow(Float(headDim), -0.5)
        self.qkvProj = try CaramelLinear(weights, prefix + ".qkv_proj", bits: bits, groupSize: groupSize)
        self.oProj = try CaramelLinear(weights, prefix + ".o_proj", bits: bits, groupSize: groupSize)
    }

    /// Full-sequence attention, optionally continuing a past KV cache (voice prefix).
    func prefill(_ x: MLXArray, rope: (MLXArray, MLXArray)?, causal: Bool,
                 pastK: MLXArray?, pastV: MLXArray?) -> (MLXArray, MLXArray, MLXArray) {
        let b = x.dim(0)
        let l = x.dim(1)
        let parts = qkvProj(x).split(indices: [qDim, qDim + kvDim], axis: -1)
        var q = parts[0].reshaped([b, l, heads, headDim]).transposed(0, 2, 1, 3)
        var k = parts[1].reshaped([b, l, kvHeads, headDim]).transposed(0, 2, 1, 3)
        let v = parts[2].reshaped([b, l, kvHeads, headDim]).transposed(0, 2, 1, 3)
        if let rope {
            (q, k) = applyRope(q, k, rope.0, rope.1)
        }
        if let pastK, let pastV {
            k = concatenated([pastK, k], axis: 2)
            let vv = concatenated([pastV, v], axis: 2)
            let out = MLXFast.scaledDotProductAttention(
                queries: q, keys: k, values: vv, scale: scale,
                mask: causal ? .causal : .none)
            let o = oProj(out.transposed(0, 2, 1, 3).reshaped([b, l, qDim]))
            return (o, k, vv)
        }
        let out = MLXFast.scaledDotProductAttention(
            queries: q, keys: k, values: v, scale: scale,
            mask: causal ? .causal : .none)
        let o = oProj(out.transposed(0, 2, 1, 3).reshaped([b, l, qDim]))
        return (o, k, v)
    }

    /// Single-token step against a padded KV cache, writing position `pos`.
    func step(_ x: MLXArray, rope: (MLXArray, MLXArray)?, kc: MLXArray, vc: MLXArray,
              pos: Int, mask: MLXArray) -> (MLXArray, MLXArray, MLXArray) {
        let b = x.dim(0)
        let parts = qkvProj(x).split(indices: [qDim, qDim + kvDim], axis: -1)
        var q = parts[0].reshaped([b, 1, heads, headDim]).transposed(0, 2, 1, 3)
        var k = parts[1].reshaped([b, 1, kvHeads, headDim]).transposed(0, 2, 1, 3)
        let v = parts[2].reshaped([b, 1, kvHeads, headDim]).transposed(0, 2, 1, 3)
        if let rope {
            (q, k) = applyRope(q, k, rope.0, rope.1)
        }
        let idx = MLX.arange(kc.dim(2), dtype: .int32).reshaped([1, 1, kc.dim(2), 1])
        let write = which(idx .== Int32(pos), MLXArray(true), MLXArray(false))
        let newK = which(write, k, kc)
        let newV = which(write, v, vc)
        let out = MLXFast.scaledDotProductAttention(
            queries: q, keys: newK, values: newV, scale: scale, mask: .array(mask))
        let o = oProj(out.transposed(0, 2, 1, 3).reshaped([b, 1, qDim]))
        return (o, newK, newV)
    }
}

struct CaramelSwiGLU {
    let intermediate: Int
    let gateUp: CaramelLinear
    let down: CaramelLinear

    init(_ weights: [String: MLXArray], _ prefix: String, intermediate: Int,
         bits: Int, groupSize: Int) throws {
        self.intermediate = intermediate
        self.gateUp = try CaramelLinear(weights, prefix + ".gate_up_proj", bits: bits, groupSize: groupSize)
        self.down = try CaramelLinear(weights, prefix + ".down_proj", bits: bits, groupSize: groupSize)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let parts = gateUp(x).split(parts: 2, axis: -1)
        let g = parts[0]
        let u = parts[1]
        let silu = g * sigmoid(g)
        return down(silu * u)
    }
}

struct CaramelBlock {
    let attn: CaramelAttention
    let mlp: CaramelSwiGLU
    let inputNorm: CaramelRMSNorm
    let postNorm: CaramelRMSNorm

    init(_ weights: [String: MLXArray], _ prefix: String, hidden: Int, intermediate: Int,
         heads: Int, kvHeads: Int, headDim: Int, eps: Float, bits: Int, groupSize: Int) throws {
        self.attn = try CaramelAttention(
            weights, prefix + ".self_attn", heads: heads, kvHeads: kvHeads,
            headDim: headDim, bits: bits, groupSize: groupSize)
        self.mlp = try CaramelSwiGLU(
            weights, prefix + ".mlp", intermediate: intermediate, bits: bits, groupSize: groupSize)
        self.inputNorm = try CaramelRMSNorm(weights, prefix + ".input_layernorm", eps: eps)
        self.postNorm = try CaramelRMSNorm(weights, prefix + ".post_attention_layernorm", eps: eps)
    }

    func prefill(_ x: MLXArray, rope: (MLXArray, MLXArray)?, causal: Bool,
                 pastK: MLXArray?, pastV: MLXArray?) -> (MLXArray, MLXArray, MLXArray) {
        let (h, k, v) = attn.prefill(inputNorm(x), rope: rope, causal: causal, pastK: pastK, pastV: pastV)
        let y = x + h
        return (y + mlp(postNorm(y)), k, v)
    }

    func step(_ x: MLXArray, rope: (MLXArray, MLXArray)?, kc: MLXArray, vc: MLXArray,
              pos: Int, mask: MLXArray) -> (MLXArray, MLXArray, MLXArray) {
        let (h, k, v) = attn.step(inputNorm(x), rope: rope, kc: kc, vc: vc, pos: pos, mask: mask)
        let y = x + h
        return (y + mlp(postNorm(y)), k, v)
    }
}

struct CaramelStack {
    let embed: QEmbedding?
    let layers: [CaramelBlock]
    let norm: CaramelRMSNorm
    let rotary: CaramelRotary?

    init(_ weights: [String: MLXArray], _ prefix: String, hidden: Int, intermediate: Int,
         layers: Int, heads: Int, kvHeads: Int, headDim: Int, eps: Float,
         vocabSize: Int?, rotary: CaramelRotary?, bits: Int, embeddingBits: Int,
         embeddingGroupSize: Int, groupSize: Int) throws {
        if vocabSize != nil {
            self.embed = try QEmbedding(
                weights, prefix + ".embed_tokens", bits: embeddingBits, groupSize: embeddingGroupSize)
        } else {
            self.embed = nil
        }
        self.layers = try (0..<layers).map { index in
            try CaramelBlock(
                weights, prefix + ".layers.\(index)", hidden: hidden, intermediate: intermediate,
                heads: heads, kvHeads: kvHeads, headDim: headDim, eps: eps,
                bits: bits, groupSize: groupSize)
        }
        self.norm = try CaramelRMSNorm(weights, prefix + ".norm", eps: eps)
        self.rotary = rotary
    }

    func prefill(_ x: MLXArray, causal: Bool = true,
                 pastKeys: [MLXArray]? = nil, pastValues: [MLXArray]? = nil,
                 posOffset: Int = 0) -> (MLXArray, [MLXArray], [MLXArray]) {
        let rope = rotary?.slice(length: x.dim(1), offset: posOffset)
        var keys: [MLXArray] = []
        var values: [MLXArray] = []
        keys.reserveCapacity(layers.count)
        values.reserveCapacity(layers.count)
        var h = x
        for (i, layer) in layers.enumerated() {
            let (out, k, v) = layer.prefill(
                h, rope: rope, causal: causal,
                pastK: pastKeys?[i], pastV: pastValues?[i])
            h = out
            keys.append(k)
            values.append(v)
        }
        return (norm(h), keys, values)
    }

    func step(_ x: MLXArray, keys: inout [MLXArray], values: inout [MLXArray],
              pos: Int, mask: MLXArray) -> MLXArray {
        let rope = rotary?.at(pos)
        var h = x
        for (i, layer) in layers.enumerated() {
            let (out, k, v) = layer.step(h, rope: rope, kc: keys[i], vc: values[i], pos: pos, mask: mask)
            h = out
            keys[i] = k
            values[i] = v
        }
        return norm(h)
    }
}

struct CaramelPatchEncoder {
    let specialToken: MLXArray
    let inProj: CaramelLinear
    let encoder: CaramelStack
    let hidden: Int
    let patchSize: Int
    let featDim: Int

    init(_ weights: [String: MLXArray], _ prefix: String, cfg: CaramelConfig,
         rotary: CaramelRotary, groupSize: Int) throws {
        guard let special = weights[prefix + ".special_token"] else {
            throw CaramelError.missingWeights(prefix + ".special_token")
        }
        self.specialToken = special
        self.hidden = cfg.encoder.hidden_size
        self.patchSize = cfg.patch_size
        self.featDim = cfg.feat_dim
        self.inProj = try CaramelLinear(
            weights, prefix + ".in_proj", bits: cfg.sensitive_bits, groupSize: groupSize)
        self.encoder = try CaramelStack(
            weights, prefix + ".encoder", hidden: cfg.encoder.hidden_size,
            intermediate: cfg.encoder.intermediate_size, layers: cfg.encoder.num_layers,
            heads: cfg.encoder.num_heads, kvHeads: cfg.backbone.num_kv_heads,
            headDim: cfg.encoder.head_dim, eps: Float(cfg.backbone.rms_eps),
            vocabSize: nil, rotary: rotary, bits: cfg.encoder_bits, embeddingBits: cfg.embedding_bits,
            embeddingGroupSize: groupSize, groupSize: groupSize)
    }

    /// `[B, T, P, featDim]` -> `[B, T, hidden]`.
    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let b = x.dim(0)
        let t = x.dim(1)
        let p = x.dim(2)
        let h = inProj(x)
        let cls = MLX.broadcast(specialToken.asType(h.dtype), to: [b, t, 1, hidden])
        let input = concatenated([cls, h], axis: 2).reshaped([b * t, p + 1, hidden])
        let out = encoder.prefill(input, causal: false).0
        return out[0..., 0..<1, 0...].reshaped([b, t, hidden])
    }
}

struct CaramelTimeMLP {
    let linear1: CaramelLinear
    let linear2: CaramelLinear

    init(_ weights: [String: MLXArray], _ prefix: String, bits: Int, groupSize: Int) throws {
        linear1 = try CaramelLinear(weights, prefix + ".linear_1", bits: bits, groupSize: groupSize)
        linear2 = try CaramelLinear(weights, prefix + ".linear_2", bits: bits, groupSize: groupSize)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let h = linear1(x)
        return linear2(h * sigmoid(h))
    }
}

struct CaramelFlowEstimator {
    let hidden: Int
    let featDim: Int
    let patchSize: Int
    let inProj: CaramelLinear
    let condProj: CaramelLinear
    let outProj: CaramelLinear
    let timeMLP: CaramelTimeMLP
    let deltaTimeMLP: CaramelTimeMLP
    let decoder: CaramelStack

    init(_ weights: [String: MLXArray], _ prefix: String, cfg: CaramelConfig,
         rotary: CaramelRotary, groupSize: Int) throws {
        let bits = cfg.flow_bits
        self.hidden = cfg.flow.hidden_size
        self.featDim = cfg.feat_dim
        self.patchSize = cfg.patch_size
        self.inProj = try CaramelLinear(weights, prefix + ".in_proj", bits: bits, groupSize: groupSize)
        self.condProj = try CaramelLinear(weights, prefix + ".cond_proj", bits: bits, groupSize: groupSize)
        self.outProj = try CaramelLinear(weights, prefix + ".out_proj", bits: bits, groupSize: groupSize)
        self.timeMLP = try CaramelTimeMLP(weights, prefix + ".time_mlp", bits: bits, groupSize: groupSize)
        self.deltaTimeMLP = try CaramelTimeMLP(
            weights, prefix + ".delta_time_mlp", bits: bits, groupSize: groupSize)
        self.decoder = try CaramelStack(
            weights, prefix + ".decoder", hidden: cfg.flow.hidden_size,
            intermediate: cfg.flow.intermediate_size, layers: cfg.flow.num_layers,
            heads: cfg.flow.num_heads, kvHeads: cfg.backbone.num_kv_heads,
            headDim: cfg.flow.head_dim, eps: Float(cfg.backbone.rms_eps),
            vocabSize: nil, rotary: rotary, bits: bits, embeddingBits: cfg.embedding_bits,
            embeddingGroupSize: groupSize, groupSize: groupSize)
    }

    /// `1000 * t` sinusoidal embedding, concatenated sin/cos, bf16 `[1, hidden]`.
    func sinEmb(_ value: Float) -> MLXArray {
        let half = hidden / 2
        var freqs = [Float](repeating: 0, count: half)
        let denom = Float(half - 1)
        let logBase = Float(-log(10000.0))
        for i in 0..<half {
            freqs[i] = exp(Float(i) * (logBase / denom))
        }
        var values = [Float](repeating: 0, count: hidden)
        for i in 0..<half {
            let angle = 1000.0 * value * freqs[i]
            values[i] = sin(angle)
            values[half + i] = cos(angle)
        }
        return MLXArray(values, [1, hidden]).asType(.bfloat16)
    }

    /// One row per flow step: `time_mlp(sin(t)) + delta_time_mlp(sin(0))`, each `[1, 1, hidden]`.
    func timeTable(_ tSpan: [Float]) -> [MLXArray] {
        let dt0 = deltaTimeMLP(sinEmb(0))
        var table: [MLXArray] = []
        table.reserveCapacity(max(0, tSpan.count - 1))
        for t in tSpan.dropLast() {
            let row = timeMLP(sinEmb(t)) + dt0
            table.append(row.reshaped([1, 1, hidden]))
        }
        eval(table)
        return table
    }

    func velocity(_ x: MLXArray, bothMu: MLXArray, tEmb: MLXArray, bothCond: MLXArray) -> MLXArray {
        let xp = inProj(x)
        let batch = bothMu.dim(0)
        let t = MLX.broadcast(tEmb, to: [batch, 1, hidden])
        let xpBoth = concatenated([xp, xp], axis: 0)
        let seq = concatenated([bothMu, t, bothCond, xpBoth], axis: 1)
        let hidden = decoder.prefill(seq, causal: false).0
        let condLen = bothCond.dim(1)
        let muLen = bothMu.dim(1)
        return outProj(hidden[0..., (condLen + muLen + 1)..., 0...])
    }
}

/// The Caramel-2 acoustic model: language/residual backbones, patch encoder,
/// FSQ bottleneck, and flow estimator. Mirrors `CaramelAcousticModel` in caramel.py.
struct CaramelAcousticModel {
    let cfg: CaramelConfig
    let baseLm: CaramelStack
    let residualLm: CaramelStack
    let featEncoder: CaramelPatchEncoder
    let estimator: CaramelFlowEstimator
    let fsqIn: CaramelLinear
    let fsqOut: CaramelLinear
    let fsqScale: Float
    let encToLm: CaramelLinear
    let lmToDit: CaramelLinear
    let resToDit: CaramelLinear
    let fusionConcat: CaramelLinear
    let stopProj: CaramelLinear
    let stopHead: CaramelLinear

    init(weights: [String: MLXArray], cfg: CaramelConfig) throws {
        self.cfg = cfg
        let g = cfg.quantization_group_size
        let b = cfg.backbone
        let lmRotary = CaramelRotary(
            headDim: b.head_dim, theta: b.rope_theta, maxPos: b.max_pos,
            origMaxPos: b.rope_orig_max_pos, shortFactor: b.rope_short_factor,
            longFactor: b.rope_long_factor, cacheLen: cfg.max_length)
        let localRotary = CaramelRotary(
            headDim: cfg.flow.head_dim, theta: b.rope_theta, maxPos: b.max_pos,
            origMaxPos: b.rope_orig_max_pos, shortFactor: b.rope_short_factor,
            longFactor: b.rope_long_factor, cacheLen: 64)
        self.baseLm = try CaramelStack(
            weights, "base_lm", hidden: b.hidden_size, intermediate: b.intermediate_size,
            layers: b.num_layers, heads: b.num_heads, kvHeads: b.num_kv_heads,
            headDim: b.head_dim, eps: Float(b.rms_eps), vocabSize: b.vocab_size,
            rotary: lmRotary, bits: cfg.backbone_bits, embeddingBits: cfg.embedding_bits,
            embeddingGroupSize: g, groupSize: g)
        self.residualLm = try CaramelStack(
            weights, "residual_lm", hidden: b.hidden_size, intermediate: b.intermediate_size,
            layers: b.residual_layers, heads: b.num_heads, kvHeads: b.num_kv_heads,
            headDim: b.head_dim, eps: Float(b.rms_eps), vocabSize: nil,
            rotary: b.residual_no_rope ? nil : lmRotary, bits: cfg.backbone_bits,
            embeddingBits: cfg.embedding_bits, embeddingGroupSize: g, groupSize: g)
        self.featEncoder = try CaramelPatchEncoder(
            weights, "feat_encoder", cfg: cfg, rotary: localRotary, groupSize: g)
        self.estimator = try CaramelFlowEstimator(
            weights, "estimator", cfg: cfg, rotary: localRotary, groupSize: g)
        self.fsqIn = try CaramelLinear(weights, "fsq_layer.in_proj", bits: cfg.sensitive_bits, groupSize: g)
        self.fsqOut = try CaramelLinear(weights, "fsq_layer.out_proj", bits: cfg.sensitive_bits, groupSize: g)
        self.fsqScale = Float(cfg.fsq_scale)
        self.encToLm = try CaramelLinear(weights, "enc_to_lm_proj", bits: cfg.sensitive_bits, groupSize: g)
        self.lmToDit = try CaramelLinear(weights, "lm_to_dit_proj", bits: cfg.sensitive_bits, groupSize: g)
        self.resToDit = try CaramelLinear(weights, "res_to_dit_proj", bits: cfg.sensitive_bits, groupSize: g)
        self.fusionConcat = try CaramelLinear(weights, "fusion_concat_proj", bits: cfg.sensitive_bits, groupSize: g)
        self.stopProj = try CaramelLinear(weights, "stop_proj", bits: cfg.sensitive_bits, groupSize: g)
        self.stopHead = try CaramelLinear(weights, "stop_head", bits: cfg.sensitive_bits, groupSize: g)
    }

    func fsq(_ x: MLXArray) -> MLXArray {
        let h = tanh(fsqIn(x))
        return fsqOut((h * fsqScale).round() / fsqScale)
    }
}
