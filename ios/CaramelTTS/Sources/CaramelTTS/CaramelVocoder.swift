import Foundation
import MLX

/// Swift port of `CaramelVocoder`: causal 1-D convolutions, Snake activations,
/// transposed-convolution upsampling and convolution history for live chunks.
/// Shapes follow MLX's NLC convention `[batch, time, channels]`.
struct CaramelVocoder {
    struct ResidualUnit {
        let a0: MLXArray
        let w1: MLXArray
        let b1: MLXArray
        let groups1: Int
        let dilation: Int
        let pad: Int
        let a2: MLXArray
        let w3: MLXArray
        let b3: MLXArray
    }

    struct Block {
        let srScale: MLXArray
        let srBias: MLXArray
        let upA: MLXArray
        let upW: MLXArray
        let upB: MLXArray
        let stride: Int
        let trim: Int
        let units: [ResidualUnit]
    }

    let in0W: MLXArray
    let in0B: MLXArray
    let in0Groups: Int
    let in1W: MLXArray
    let in1B: MLXArray
    let blocks: [Block]
    let outA: MLXArray
    let outW: MLXArray
    let outB: MLXArray

    init(weights: [String: MLXArray], rates: [Int]) throws {
        let sd = weights.mapValues { $0.asType(.float32) }
        func need(_ key: String) throws -> MLXArray {
            guard let value = sd[key] else { throw CaramelError.missingWeights("vocoder." + key) }
            return value
        }
        self.in0W = try need("in0.w")
        self.in0B = try need("in0.b")
        self.in0Groups = in0W.dim(0)
        self.in1W = try need("in1.w")
        self.in1B = try need("in1.b")
        var blocks: [Block] = []
        for (bi, stride) in rates.enumerated() {
            let bp = "b\(bi)"
            let pad = Int(ceil(Double(stride) / 2.0))
            var units: [ResidualUnit] = []
            for (ri, dil) in [1, 3, 9].enumerated() {
                let rp = "\(bp).r\(ri)"
                let w1 = try need(rp + ".w1")
                units.append(ResidualUnit(
                    a0: try need(rp + ".a0"), w1: w1, b1: try need(rp + ".b1"),
                    groups1: w1.dim(0), dilation: dil, pad: 6 * dil,
                    a2: try need(rp + ".a2"), w3: try need(rp + ".w3"), b3: try need(rp + ".b3")))
            }
            blocks.append(Block(
                srScale: try need(bp + ".sr_scale"), srBias: try need(bp + ".sr_bias"),
                upA: try need(bp + ".up_a"), upW: try need(bp + ".up_w"),
                upB: try need(bp + ".up_b"), stride: stride,
                trim: pad * 2 - (stride % 2), units: units))
        }
        self.blocks = blocks
        self.outA = try need("out.a")
        self.outW = try need("out.w")
        self.outB = try need("out.b")
    }

    private static func snake(_ x: MLXArray, _ a: MLXArray) -> MLXArray {
        let s = sin(a * x)
        return x + (1.0 / (a + 1e-9)) * (s * s)
    }

    private static func zeroPadLeft(_ x: MLXArray, _ pad: Int) -> MLXArray {
        guard pad > 0 else { return x }
        let zeros = MLX.zeros([x.dim(0), pad, x.dim(2)], dtype: x.dtype)
        return concatenated([zeros, x], axis: 1)
    }

    private static func cconv(_ x: MLXArray, _ w: MLXArray, _ b: MLXArray, pad: Int = 0,
                              dil: Int = 1, groups: Int = 1) -> MLXArray {
        let input = pad > 0 ? zeroPadLeft(x, pad) : x
        return conv1d(input, w, stride: 1, padding: 0, dilation: dil, groups: groups) + b
    }

    private static func causal(_ key: String, _ x: MLXArray, _ w: MLXArray, _ b: MLXArray,
                               pad: Int, groups: Int = 1, dil: Int = 1,
                               state: inout [String: MLXArray]) -> MLXArray {
        var input: MLXArray
        if let past = state[key] {
            input = concatenated([past, x], axis: 1)
        } else {
            input = zeroPadLeft(x, pad)
        }
        let length = input.dim(1)
        state[key] = input[0..., (length - pad)..<length, 0...]
        return cconv(input, w, b, pad: 0, dil: dil, groups: groups)
    }

    /// Decode `[1, T, featDim]` latents to mono 48 kHz samples.
    /// `state` carries convolution history between chunks; pass an empty dictionary
    /// for a whole utterance or keep one across streamed chunks.
    func decode(_ latents: MLXArray, state: inout [String: MLXArray]) -> MLXArray {
        var x = Self.causal(
            "in", latents.asType(.float32), in0W, in0B, pad: 6, groups: in0Groups, state: &state)
        x = Self.cconv(x, in1W, in1B)

        for (i, block) in blocks.enumerated() {
            x = Self.snake(x * block.srScale + block.srBias, block.upA)
            x = convTransposed1d(x, block.upW, stride: block.stride, padding: 0)
            if block.trim > 0 {
                let length = x.dim(1)
                let tail = x[0..., (length - block.trim)..<length, 0...]
                x = x[0..., 0..<(length - block.trim), 0...]
                let trimKey = "block.\(i)"
                if let carried = state[trimKey] {
                    let overlap = x[0..., 0..<block.trim, 0...] + carried
                    x = concatenated([overlap, x[0..., block.trim..., 0...]], axis: 1)
                }
                state[trimKey] = tail
            }
            x = x + block.upB

            for (j, unit) in block.units.enumerated() {
                let y = Self.causal(
                    "\(i).\(j)", Self.snake(x, unit.a0), unit.w1, unit.b1,
                    pad: unit.pad, groups: unit.groups1, dil: unit.dilation, state: &state)
                x = x + Self.cconv(Self.snake(y, unit.a2), unit.w3, unit.b3)
            }
        }
        x = tanh(Self.causal("out", Self.snake(x, outA), outW, outB, pad: 6, state: &state))
        return x.reshaped([-1])
    }
}
