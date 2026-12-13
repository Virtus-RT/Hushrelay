import Accelerate
import AVFAudio
import Foundation

/// The voice in about 1.5 s of speech, as numbers: biometric, so it lives only in RAM. It is neither
/// `Codable` nor printable, it is zeroed when the diarizer clears it and again when it is freed, and no
/// code path writes it anywhere (the Mac's invariant in `src/meeting/speakers/diarize/mod.rs`).
nonisolated final class MeetingVoicePrint: @unchecked Sendable {
    fileprivate(set) var values: [Float]

    init(_ values: [Float]) {
        self.values = values
    }

    deinit {
        zeroize()
    }

    var count: Int { values.count }

    /// Whether every number is zero: true once cleared.
    var isZeroed: Bool { values.allSatisfy { $0 == 0 } }

    func zeroize() {
        values.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            memset_s(base, buffer.count * MemoryLayout<Float>.stride, 0, buffer.count * MemoryLayout<Float>.stride)
        }
    }

    /// Adds `other` into this one, number by number (a voice's running total).
    func add(_ other: MeetingVoicePrint) {
        guard other.count == count else { return }
        vDSP.add(values, other.values, result: &values)
    }
}

/// Turns speech into voice prints, one per window. Swappable, so a trained speaker model can replace the
/// built-in one after an on-device bake-off without touching the diarizer.
nonisolated protocol MeetingVoiceEmbedding: Sendable {
    /// Prints for consecutive windows of `samples` (16 kHz mono); windows with too little voice give none.
    func prints(of samples: [Float]) -> [MeetingVoicePrint]
}

/// The built-in voice print: the shape of the voice's spectrum (mel-cepstral coefficients 1 to 19, their
/// mean and spread over each 1.5 s window of voiced frames). CPU only through Accelerate, no model file, no
/// download, nothing off the iPhone, so it runs while the phone is locked. A coarse signal, tuned for
/// separating a few people around one table; uncalibrated on real rooms.
nonisolated final class SpectralVoiceEmbedder: MeetingVoiceEmbedding, @unchecked Sendable {
    static let sampleRate = 16_000
    static let frameLength = 400 // 25 ms
    static let hop = 160 // 10 ms
    static let windowFrames = 150 // 1.5 s
    static let windowHop = 75 // 0.75 s
    static let melBands = 40
    static let coefficients = 19 // c1 to c19; c0 is loudness, not voice
    /// A frame quieter than this (RMS) is not voice.
    static let minimumLevel: Float = 0.003
    /// A frame more than 30 dB under the window's loudest is not voice.
    static let dynamicRange: Float = 1_000
    /// A window needs at least this share of voiced frames.
    static let minimumVoiced = 0.5

    /// Each print's length: means, then spreads.
    static var dimensions: Int { coefficients * 2 }

    private let log2n: vDSP_Length = 9
    private var fftLength: Int { 1 << Int(log2n) }
    private let setup: FFTSetup
    private let hamming: [Float]
    /// `melBands` rows of `fftLength / 2 + 1` weights.
    private let melWeights: [[Float]]
    /// `coefficients` rows of `melBands` DCT-II weights, from c1.
    private let dct: [[Float]]

    init() {
        setup = vDSP_create_fftsetup(9, FFTRadix(kFFTRadix2))!
        hamming = vDSP.window(ofType: Float.self, usingSequence: .hamming, count: Self.frameLength, isHalfWindow: false)
        melWeights = Self.melFilterbank(bins: (1 << 9) / 2 + 1)
        dct = (1...Self.coefficients).map { k in
            (0..<Self.melBands).map { n in
                cos(Float.pi * Float(k) * (Float(n) + 0.5) / Float(Self.melBands))
            }
        }
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
    }

    func prints(of samples: [Float]) -> [MeetingVoicePrint] {
        let frames = frameFeatures(samples)
        guard frames.count >= Self.windowFrames / 2 else { return [] }
        var prints: [MeetingVoicePrint] = []
        var start = 0
        repeat {
            let end = min(start + Self.windowFrames, frames.count)
            if end - start >= Self.windowFrames / 2, let print = windowPrint(frames[start..<end]) { prints.append(print) }
            start += Self.windowHop
        } while start + Self.windowFrames / 2 < frames.count
        return prints
    }

    // MARK: Frames

    private struct Frame {
        var energy: Float
        var cepstrum: [Float]
    }

    private func frameFeatures(_ samples: [Float]) -> [Frame] {
        guard samples.count >= Self.frameLength else { return [] }
        let half = fftLength / 2
        var frames: [Frame] = []
        frames.reserveCapacity(samples.count / Self.hop)
        var padded = [Float](repeating: 0, count: fftLength)
        var real = [Float](repeating: 0, count: half)
        var imaginary = [Float](repeating: 0, count: half)
        var power = [Float](repeating: 0, count: half + 1)
        defer {
            // Spectra are voice too: nothing of them outlives the call.
            for index in padded.indices { padded[index] = 0 }
            for index in real.indices { real[index] = 0; imaginary[index] = 0 }
            for index in power.indices { power[index] = 0 }
        }
        var offset = 0
        while offset + Self.frameLength <= samples.count {
            samples.withUnsafeBufferPointer { source in
                let frame = UnsafeBufferPointer(rebasing: source[offset..<(offset + Self.frameLength)])
                vDSP.multiply(frame, hamming, result: &padded[0..<Self.frameLength])
            }
            let energy = vDSP.sumOfSquares(padded[0..<Self.frameLength]) / Float(Self.frameLength)
            real.withUnsafeMutableBufferPointer { realBuffer in
                imaginary.withUnsafeMutableBufferPointer { imaginaryBuffer in
                    var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imaginaryBuffer.baseAddress!)
                    padded.withUnsafeBufferPointer { input in
                        input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                }
            }
            power[0] = real[0] * real[0]
            power[half] = imaginary[0] * imaginary[0]
            for bin in 1..<half { power[bin] = real[bin] * real[bin] + imaginary[bin] * imaginary[bin] }
            let logMel = melWeights.map { weights in log(max(vDSP.dot(weights, power), 1e-10)) }
            let cepstrum = dct.map { vDSP.dot($0, logMel) }
            frames.append(Frame(energy: energy, cepstrum: cepstrum))
            offset += Self.hop
        }
        return frames
    }

    /// Mean and spread of the voiced frames' cepstra; nil when too few frames are voice.
    private func windowPrint(_ frames: ArraySlice<Frame>) -> MeetingVoicePrint? {
        let loudest = frames.map(\.energy).max() ?? 0
        let floor = max(Self.minimumLevel * Self.minimumLevel, loudest / Self.dynamicRange)
        let voiced = frames.filter { $0.energy >= floor }
        guard Double(voiced.count) >= Double(frames.count) * Self.minimumVoiced, voiced.count >= 2 else { return nil }
        var mean = [Float](repeating: 0, count: Self.coefficients)
        for frame in voiced { vDSP.add(mean, frame.cepstrum, result: &mean) }
        mean = vDSP.divide(mean, Float(voiced.count))
        var spread = [Float](repeating: 0, count: Self.coefficients)
        for frame in voiced {
            let difference = vDSP.subtract(frame.cepstrum, mean)
            vDSP.add(spread, vDSP.multiply(difference, difference), result: &spread)
        }
        spread = vDSP.divide(spread, Float(voiced.count)).map { $0.squareRoot() }
        return MeetingVoicePrint(mean + spread)
    }

    // MARK: Mel filterbank

    private static func mel(_ hertz: Float) -> Float { 2_595 * log10(1 + hertz / 700) }
    private static func hertz(_ mel: Float) -> Float { 700 * (pow(10, mel / 2_595) - 1) }

    /// Triangular filters from 80 Hz to 7.6 kHz, equally spaced on the mel scale.
    private static func melFilterbank(bins: Int) -> [[Float]] {
        let low = mel(80)
        let high = mel(7_600)
        let edges = (0...(melBands + 1)).map { hertz(low + (high - low) * Float($0) / Float(melBands + 1)) }
        let binHertz = Float(sampleRate) / Float((bins - 1) * 2)
        return (0..<melBands).map { band in
            let (left, center, right) = (edges[band], edges[band + 1], edges[band + 2])
            return (0..<bins).map { bin in
                let frequency = Float(bin) * binHertz
                if frequency <= left || frequency >= right { return 0 }
                return frequency <= center ? (frequency - left) / (center - left) : (right - frequency) / (right - center)
            }
        }
    }
}

/// Reads a chunk's 16 kHz mono audio into RAM for the diarizer while its file still exists.
nonisolated enum MeetingChunkSamples {
    /// The chunk's voice prints; the samples read for them are zeroed before this returns.
    static func prints(_ url: URL, embedder: any MeetingVoiceEmbedding) -> [MeetingVoicePrint] {
        guard var samples = read(url) else { return [] }
        defer {
            samples.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                memset_s(base, buffer.count * MemoryLayout<Float>.stride, 0, buffer.count * MemoryLayout<Float>.stride)
            }
        }
        return embedder.prints(of: samples)
    }

    static func read(_ url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil,
              let channel = buffer.floatChannelData?[0] else { return nil }
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        memset_s(channel, Int(buffer.frameCapacity) * MemoryLayout<Float>.stride, 0, Int(buffer.frameCapacity) * MemoryLayout<Float>.stride)
        return samples
    }
}
