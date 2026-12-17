import Foundation
import MLX
import MLXRandom

public struct CaramelAudio: Sendable {
    public let samples: [Float]
    public let sampleRate: Int

    public var duration: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(samples.count) / Double(sampleRate)
    }
}

/// Swift port of Caramel-2 (`CaramelEngine` in caramel.py) running on MLX.
/// Loads the quantized checkpoint once and generates speech fully on device.
public final class CaramelEngine: @unchecked Sendable {
    public let config: CaramelConfig
    public let tokenizer: CaramelTokenizer
    public let sampleRate: Int

    // MLX uses shared random state. A replacement stream must wait for a
    // cancelled stream to leave its current vocoder chunk.
    static let inferenceLock = NSLock()
    private let model: CaramelAcousticModel
    private let vocoder: CaramelVocoder
    private let voices: [String: CaramelVoicePrefix]

    struct CaramelVoicePrefix {
        let bk: MLXArray
        let bv: MLXArray
        let rk: MLXArray
        let rv: MLXArray
        let vec: [Float]
    }

    struct Schedule {
        let dts: [Float]
        let ws: [Float]
        let tEmbs: [MLXArray]
        let zero: Int
    }

    struct Prefix {
        let lmH: MLXArray
        let resH: MLXArray
        let prefixCond: MLXArray
        let baseKeys: [MLXArray]
        let baseValues: [MLXArray]
        let resKeys: [MLXArray]
        let resValues: [MLXArray]
        let prefixLen: Int
        let cap: Int
        let cacheLen: Int
    }

    public init(weightsDirectory: URL, config: CaramelConfig? = nil,
                tokenizer: CaramelTokenizer? = nil) throws {
        #if targetEnvironment(simulator)
        throw CaramelError.unsupportedPlatform
        #else
        let resolvedConfig = try config ?? CaramelConfig.bundled()
        let resolvedTokenizer = try tokenizer ?? CaramelTokenizer.bundled()
        let built = try Self.withRuntimeDevice {
            try Self.build(weightsDirectory: weightsDirectory, config: resolvedConfig)
        }
        self.config = resolvedConfig
        self.tokenizer = resolvedTokenizer
        self.sampleRate = resolvedConfig.sample_rate
        self.model = built.model
        self.vocoder = built.vocoder
        self.voices = built.voices
        #endif
    }

    private struct Built {
        let model: CaramelAcousticModel
        let vocoder: CaramelVocoder
        let voices: [String: CaramelVoicePrefix]
    }

    private static func build(weightsDirectory: URL, config: CaramelConfig) throws -> Built {
        #if !targetEnvironment(simulator)
        Memory.cacheLimit = 64 * 1024 * 1024
        #endif

        func load(_ name: String) throws -> [String: MLXArray] {
            let url = weightsDirectory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw CaramelError.missingWeights(name)
            }
            return try loadArrays(url: url)
        }

        let modelWeights = try load("model.safetensors")
        let vocoderWeights = try load("vocoder.safetensors")
        let voiceWeights = try load("voices.safetensors")

        let model = try CaramelAcousticModel(weights: modelWeights, cfg: config)
        let vocoder = try CaramelVocoder(weights: vocoderWeights, rates: config.vocoder_rates)

        var voices: [String: CaramelVoicePrefix] = [:]
        for name in ["caramel-2-female", "caramel-2-male"] {
            let prefix = name + "."
            guard let bk = voiceWeights[prefix + "bk"], let bv = voiceWeights[prefix + "bv"],
                  let rk = voiceWeights[prefix + "rk"], let rv = voiceWeights[prefix + "rv"],
                  let vec = voiceWeights[prefix + "vec"]
            else { throw CaramelError.missingVoice(name) }
            voices[name] = CaramelVoicePrefix(
                bk: bk.asType(.bfloat16), bv: bv.asType(.bfloat16),
                rk: rk.asType(.bfloat16), rv: rv.asType(.bfloat16),
                vec: vec.asType(.float32).asArray(Float.self))
        }
        return Built(model: model, vocoder: vocoder, voices: voices)
    }

    public var availableVoices: [String] { Array(voices.keys).sorted() }

    // MARK: - Dynamic schedule

    private static func guidanceSchedule(steps: Int) -> (tSpan: [Float], w: [Float], zero: Int) {
        let lo: Float = 1.25
        let hi: Float = 1.80
        var t = [Float](repeating: 0, count: steps + 1)
        for i in 0...steps {
            let raw = 1.0 - Float(i) / Float(steps)
            t[i] = raw + (cos(Float.pi / 2.0 * raw) - 1.0 + raw)
        }
        let zero = max(1, Int(Float(steps + 1) * 0.04))
        var w: [Float] = []
        w.reserveCapacity(steps)
        w.append(contentsOf: [Float](repeating: 0, count: min(zero, steps)))
        let count = steps - zero
        if count > 0 {
            let denom = Float(max(1, count - 1))
            for i in 0..<count {
                let u0 = Float(i) / denom
                let u = (1.0 - cos(Float.pi * u0)) / 2.0
                w.append(lo + (hi - lo) * u)
            }
        }
        return (t, w, zero)
    }

    private func schedule(steps: Int) -> Schedule {
        let (tSpan, w, zero) = Self.guidanceSchedule(steps: steps)
        var dts = [Float](repeating: 0, count: steps)
        for i in 0..<steps { dts[i] = tSpan[i] - tSpan[i + 1] }
        let tEmbs = model.estimator.timeTable(tSpan)
        return Schedule(dts: dts, ws: w, tEmbs: tEmbs, zero: zero)
    }

    // MARK: - Prefix

    private func preparePrefix(text: String, voice: String, tone: CaramelTone) throws -> Prefix {
        guard let voicePrefix = voices[voice] else {
            throw CaramelError.unknownVoice(voice)
        }
        let prompt = tone.prompt.isEmpty ? text : "(\(tone.prompt))\(text)"
        var textIDs = try tokenizer.encode(prompt)
        textIDs.append(CaramelTokenizer.audioStartID)
        let refPrefixLen = voicePrefix.bk.dim(3)
        let prefixLen = refPrefixLen + textIDs.count
        guard prefixLen + 1 < config.max_length else { throw CaramelError.textTooLong }
        var cap = min(4096, 6 * (textIDs.count - 1) + 10)
        var cacheLen = 512
        while cacheLen < prefixLen + cap + 4 { cacheLen *= 2 }
        cacheLen = min(cacheLen, config.max_length)
        cap = min(cap, max(1, cacheLen - prefixLen - 1))

        let ids = MLXArray(textIDs, [1, textIDs.count])
        let textEmb = model.baseLm.embed!(ids)
        let (encOut, baseKeys, baseValues) = model.baseLm.prefill(
            textEmb, causal: true, pastKeys: voicePrefix.bk.splitParts(voicePrefix.bk.dim(0)),
            pastValues: voicePrefix.bv.splitParts(voicePrefix.bv.dim(0)), posOffset: refPrefixLen)
        let lmH = encOut[0..<1, (textIDs.count - 1)..<textIDs.count, 0...].squeezed(axis: 1)

        let zeros = MLX.zeros(encOut.shape, dtype: encOut.dtype)
        let resIn = model.fusionConcat(concatenated([encOut, zeros], axis: -1))
        let (resOut, resKeys, resValues) = model.residualLm.prefill(
            resIn, causal: true, pastKeys: voicePrefix.rk.splitParts(voicePrefix.rk.dim(0)),
            pastValues: voicePrefix.rv.splitParts(voicePrefix.rv.dim(0)), posOffset: refPrefixLen)
        let resH = resOut[0..<1, (textIDs.count - 1)..<textIDs.count, 0...].squeezed(axis: 1)

        let pad = cacheLen - prefixLen
        func paddedKeys(_ arrays: [MLXArray]) -> [MLXArray] {
            arrays.map { array in
                let zeros = MLX.zeros(
                    [array.dim(0), array.dim(1), pad, array.dim(3)], dtype: array.dtype)
                return concatenated([array, zeros], axis: 2)
            }
        }
        let prefixCond = MLX.zeros([1, config.patch_size, config.feat_dim], dtype: .bfloat16)
        let result = Prefix(
            lmH: lmH, resH: resH, prefixCond: prefixCond,
            baseKeys: paddedKeys(baseKeys), baseValues: paddedKeys(baseValues),
            resKeys: paddedKeys(resKeys), resValues: paddedKeys(resValues),
            prefixLen: prefixLen, cap: cap, cacheLen: cacheLen)
        eval(lmH, resH, prefixCond)
        return result
    }

    // MARK: - Flow + autoregressive patch loop

    private func flowStep(x: MLXArray, bothMu: MLXArray, tEmb: MLXArray,
                          bothCond: MLXArray, w: Float, dt: Float) -> MLXArray {
        let vel = model.estimator.velocity(x, bothMu: bothMu, tEmb: tEmb, bothCond: bothCond)
        let posV = vel[0..<1, 0..., 0...]
        let negV = vel[1..<2, 0..., 0...]
        let pf = posV.asType(.float32).reshaped([1, -1])
        let nf = negV.asType(.float32).reshaped([1, -1])
        let numerator = (pf * nf).sum(axis: 1, keepDims: true)
        let denominator = (nf * nf).sum(axis: 1, keepDims: true) + 1e-8
        let st = numerator / denominator
        let base = negV * st.reshaped([1, 1, 1]).asType(posV.dtype)
        let guided = base + ((w * (posV - base).asType(.float32)).asType(posV.dtype))
        let dtArray = MLXArray(dt, dtype: x.dtype)
        return x - dtArray * guided
    }

    /// Calls `onPatch` for each generated latent patch `[1, patchSize, featDim]`.
    /// Returning `false` from `onPatch` stops generation (cancellation).
    private func forEachPatch(text: String, voice: String, tone: CaramelTone,
                              seed: UInt64, steps: Int,
                              onPatch: (MLXArray) throws -> Bool) throws {
        guard steps >= 2 else { throw CaramelError.emptyText }
        let prefix = try preparePrefix(text: text, voice: voice, tone: tone)
        let schedule = schedule(steps: steps)
        MLX.seed(seed)
        let noise = MLXRandom.normal(
            [prefix.cap, 1, config.patch_size, config.feat_dim], dtype: .bfloat16)

        var lmH = prefix.lmH
        var resH = prefix.resH
        var prefixCond = prefix.prefixCond
        var baseKeys = prefix.baseKeys
        var baseValues = prefix.baseValues
        var resKeys = prefix.resKeys
        var resValues = prefix.resValues
        let cacheLen = prefix.cacheLen
        let idx = MLX.arange(cacheLen, dtype: .int32)

        for i in 0..<prefix.cap {
            try Task.checkCancellation()
            let muLeft = model.lmToDit(lmH)
            let muRight = model.resToDit(resH)
            let mu = concatenated([muLeft, muRight], axis: -1)
                .reshaped([1, 2, config.flow.hidden_size])
            let zeros = MLX.zeros(mu.shape, dtype: mu.dtype)
            let bothMu = concatenated([mu, zeros], axis: 0)
            let cp = model.estimator.condProj(prefixCond)
            let bothCond = concatenated([cp, cp], axis: 0)

            var x = noise[i]
            for j in schedule.zero..<steps {
                x = flowStep(
                    x: x, bothMu: bothMu, tEmb: schedule.tEmbs[j], bothCond: bothCond,
                    w: schedule.ws[j], dt: schedule.dts[j])
            }
            let pred = x

            // Autoregressive step: stop logits read the previous language state.
            let stopHidden = model.stopProj(lmH)
            let stopLogits = model.stopHead(stopHidden * sigmoid(stopHidden))
            let stop = stopLogits.argMax(axis: -1).item(Int32.self)

            let emb = model.encToLm(model.featEncoder(
                pred.reshaped([1, 1, config.patch_size, config.feat_dim])))
            let pos = prefix.prefixLen + i
            let mask = which(
                idx .<= Int32(pos),
                MLXArray(Float(0), dtype: .bfloat16),
                MLXArray(Float(-1e9), dtype: .bfloat16)
            ).reshaped([1, 1, 1, cacheLen])

            let nlm = model.baseLm.step(
                emb, keys: &baseKeys, values: &baseValues, pos: pos, mask: mask)
            let nlmQ = model.fsq(nlm)
            lmH = nlmQ[0..<1, 0, 0...]
            let rin = model.fusionConcat(concatenated([nlmQ, emb], axis: -1))
            let nres = model.residualLm.step(
                rin, keys: &resKeys, values: &resValues, pos: pos, mask: mask)
            resH = nres[0..<1, 0, 0...]
            prefixCond = pred

            eval(lmH, resH, prefixCond)
            let shouldContinue = try onPatch(pred)
            if !shouldContinue { break }
            if i > 2 && stop == 1 { break }
        }
    }

    // MARK: - Public generation

    /// Whole utterance: generate, vocode, master, return samples.
    public func generate(text: String, voice: String = "caramel-2-female",
                         tone: CaramelTone = .normal, seed: UInt64 = 697,
                         steps: Int = 16) throws -> CaramelAudio {
        try withRuntimeDevice {
            var patches: [MLXArray] = []
            try forEachPatch(text: text, voice: voice, tone: tone, seed: seed, steps: steps) { patch in
                patches.append(patch)
                return true
            }
            guard !patches.isEmpty else { throw CaramelError.invalidAudio }
            let latents = concatenated(patches, axis: 1)
            var state: [String: MLXArray] = [:]
            let raw = vocoder.decode(latents, state: &state)
            let mastered = CaramelMastering.master(raw.asArray(Float.self), rate: sampleRate)
            Memory.clearCache()
            return CaramelAudio(samples: mastered, sampleRate: sampleRate)
        }
    }

    /// Streaming: calls `onChunk` with raw 48 kHz mono samples roughly every
    /// 320 ms of audio (two latent patches), then any remainder. Returning
    /// `false` from `onChunk` stops generation.
    public func stream(text: String, voice: String = "caramel-2-female",
                       tone: CaramelTone = .normal, seed: UInt64 = 697,
                       steps: Int = 7, onChunk: ([Float]) throws -> Bool) throws {
        try withRuntimeDevice {
            try streamBody(text: text, voice: voice, tone: tone, seed: seed, steps: steps, onChunk: onChunk)
        }
    }

    /// Simulator builds have no usable MLX Metal device (architecture name is
    /// nil there), so run on MLX's CPU backend; physical iPhones use the GPU.
    private static func withRuntimeDevice<T>(_ body: () throws -> T) rethrows -> T {
        #if targetEnvironment(simulator)
        return try Device.withDefaultDevice(Device(.cpu)) { try body() }
        #else
        return try body()
        #endif
    }

    private func withRuntimeDevice<T>(_ body: () throws -> T) rethrows -> T {
        Self.inferenceLock.lock()
        defer { Self.inferenceLock.unlock() }
        return try Self.withRuntimeDevice(body)
    }

    private func streamBody(text: String, voice: String, tone: CaramelTone,
                            seed: UInt64, steps: Int,
                            onChunk: ([Float]) throws -> Bool) throws {
        try Task.checkCancellation()
        var pending: [MLXArray] = []
        var vocoderState: [String: MLXArray] = [:]
        func decodePending() throws -> Bool {
            guard !pending.isEmpty else { return true }
            let latents = pending.count == 1 ? pending[0] : concatenated(pending, axis: 1)
            pending.removeAll(keepingCapacity: true)
            let samples = vocoder.decode(latents, state: &vocoderState).asArray(Float.self)
            return try onChunk(samples)
        }

        try forEachPatch(text: text, voice: voice, tone: tone, seed: seed, steps: steps) { patch in
            pending.append(patch)
            if pending.count == 2 {
                return try decodePending()
            }
            return true
        }
        _ = try decodePending()
        Memory.clearCache()
    }

    /// Convenience for callers that want the whole streamed utterance at once.
    public func streamedSamples(text: String, voice: String = "caramel-2-female",
                                tone: CaramelTone = .normal, seed: UInt64 = 697,
                                steps: Int = 7) throws -> CaramelAudio {
        var all: [Float] = []
        try stream(text: text, voice: voice, tone: tone, seed: seed, steps: steps) { chunk in
            all.append(contentsOf: chunk)
            return true
        }
        return CaramelAudio(samples: all, sampleRate: sampleRate)
    }
}

private extension MLXArray {
    /// Split a voice prefix `[layers, 1, 2, len, dim]` into per-layer `[1, 2, len, dim]`.
    func splitParts(_ count: Int) -> [MLXArray] {
        (0..<count).map { self[$0] }
    }
}
