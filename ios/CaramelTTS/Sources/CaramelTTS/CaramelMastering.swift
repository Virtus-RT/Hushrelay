import Foundation
import MLX

/// Output mastering ported from `_master_audio` in caramel.py:
/// 72 Hz high-pass, +1 dB presence peak at 2.7 kHz, -16 LUFS loudness
/// normalisation and a smooth 1 ms block true-peak limiter.
/// The Python version's optional libopus round-trip is intentionally omitted
/// on device (no ffmpeg); everything else follows the same maths.
public enum CaramelMastering {
    public static let targetLUFS: Double = -16.0
    public static let ceiling: Double = pow(10.0, -1.35 / 20.0)

    private struct Biquad {
        let b0, b1, b2, a1, a2: Double

        func apply(_ input: [Double]) -> [Double] {
            var output = [Double](repeating: 0, count: input.count)
            var z1 = 0.0
            var z2 = 0.0
            for i in 0..<input.count {
                let x = input[i]
                let y = b0 * x + z1
                z1 = b1 * x - a1 * y + z2
                z2 = b2 * x - a2 * y
                output[i] = y
            }
            return output
        }
    }

    // scipy.signal.butter(2, 72, btype="highpass", fs=48000, output="sos")
    private static let highPass72 = Biquad(
        b0: 0.99335783, b1: -1.98671567, b2: 0.99335783,
        a1: -1.98667155, a2: 0.98675978)

    // +1 dB peaking EQ at 2700 Hz, Q = 0.8 (exact RBJ formulas used in caramel.py).
    private static let presence: Biquad = {
        let rate = 48000.0
        let w = 2.0 * Double.pi * 2700.0 / rate
        let a = pow(10.0, 1.0 / 40.0)
        let alpha = sin(w) / 1.6
        let mid = -2.0 * cos(w)
        let a0 = 1.0 + alpha / a
        return Biquad(
            b0: (1.0 + alpha * a) / a0, b1: mid / a0, b2: (1.0 - alpha * a) / a0,
            a1: mid / a0, a2: (1.0 - alpha / a) / a0)
    }()

    // pyloudnorm K-weighting at 48 kHz (high shelf @ 1500 Hz, high pass @ 38 Hz).
    private static let loudnessShelf = Biquad(
        b0: 1.53518289, b1: -2.69180403, b2: 1.19842626,
        a1: -1.69069959, a2: 0.73250471)
    private static let loudnessHighPass = Biquad(
        b0: 0.9950443, b1: -1.99008859, b2: 0.9950443,
        a1: -1.99007628, a2: 0.9901009)

    public static func master(_ input: [Float], rate: Int = 48000) -> [Float] {
        guard !input.isEmpty else { return [] }
        let x = input.map(Double.init)
        let peakIn = x.map { abs($0) }.max() ?? 0
        if peakIn < 0.001 { return input }

        var y = highPass72.apply(x)
        y = presence.apply(y)

        let before = integratedLoudness(y, rate: rate)
        var gain: Double
        if before.isFinite && before > -55.0 {
            gain = min(24.0, targetLUFS - before)
        } else {
            gain = 0.0
        }

        let blockSize = rate / 1000
        let peaks = blockPeaks(y, blockSize: blockSize)
        var out = y
        for _ in 0..<3 {
            let factor = pow(10.0, gain / 20.0)
            let trims = peaks.map { min(0.0, 20.0 * log10(ceiling / max($0 * factor, 1e-9))) }
            if (trims.min() ?? 0) < 0.0 {
                let held = minFilter(trims, size: 45, origin: 10)
                let smooth = gaussianSmooth(held, sigma: 4.0, truncate: 2.5)
                out = [Double](repeating: 0, count: y.count)
                let smoothCount = smooth.count
                for i in 0..<y.count {
                    let position = Double(i) / Double(blockSize)
                    let low = min(Int(floor(position)), smoothCount - 1)
                    let high = min(low + 1, smoothCount - 1)
                    let fraction = position - Double(low)
                    let env = smooth[low] + (smooth[high] - smooth[low]) * min(max(fraction, 0), 1)
                    out[i] = y[i] * pow(10.0, (gain + env) / 20.0)
                }
            } else {
                out = y.map { $0 * factor }
            }
            let after = integratedLoudness(out, rate: rate)
            if !after.isFinite || before <= -55.0 || gain >= 24.0 || (targetLUFS - after) < 0.06 {
                break
            }
            gain = min(24.0, gain + targetLUFS - after)
        }

        let peak = out.map { abs($0) }.max() ?? 0
        if peak > ceiling {
            let scale = ceiling / peak
            out = out.map { $0 * scale }
        }
        return out.map { Float($0) }
    }

    /// ITU-R BS.1770-4 integrated loudness (mono) with pyloudnorm's 400 ms /
    /// 75% overlap block gating, matching pyln.Meter(48000).integrated_loudness.
    static func integratedLoudness(_ samples: [Double], rate: Int) -> Double {
        let paddedLength = max(samples.count, Int((Double(rate) * 0.4).rounded()))
        var padded = samples
        if padded.count < paddedLength {
            padded.append(contentsOf: [Double](repeating: 0, count: paddedLength - padded.count))
        }
        let filtered = loudnessHighPass.apply(loudnessShelf.apply(padded))
        let block = Int(0.4 * Double(rate)) // 19200
        let t = Double(padded.count) / Double(rate)
        let blocks = Int((((t - 0.4) / 0.3)).rounded()) + 1
        guard blocks > 0 else { return -.infinity }
        var z = [Double](repeating: 0, count: blocks)
        for j in 0..<blocks {
            let lower = Int(0.4 * (Double(j) * 0.25) * Double(rate))
            let upper = min(filtered.count, Int(0.4 * (Double(j) * 0.25 + 1.0) * Double(rate)))
            var sum = 0.0
            if lower < upper {
                for i in lower..<upper { sum += filtered[i] * filtered[i] }
            }
            z[j] = sum / Double(block)
        }
        let loudness = z.map { -0.691 + 10.0 * log10(max($0, 1e-30)) }
        let absolute = loudness.indices.filter { loudness[$0] >= -70.0 }
        guard !absolute.isEmpty else { return -.infinity }
        let zAvg = absolute.map { z[$0] }.reduce(0, +) / Double(absolute.count)
        let relativeThreshold = -0.691 + 10.0 * log10(max(zAvg, 1e-30)) - 10.0
        let gated = loudness.indices.filter { loudness[$0] > relativeThreshold && loudness[$0] > -70.0 }
        if gated.isEmpty { return -.infinity }
        let final = gated.map { z[$0] }.reduce(0, +) / Double(gated.count)
        return -0.691 + 10.0 * log10(max(final, 1e-30))
    }

    private static func blockPeaks(_ samples: [Double], blockSize: Int) -> [Double] {
        guard blockSize > 0 else { return [] }
        var peaks: [Double] = []
        var start = 0
        while start < samples.count {
            let end = min(samples.count, start + blockSize)
            var value = 0.0
            for i in start..<end { value = max(value, abs(samples[i])) }
            peaks.append(value)
            start = end
        }
        return peaks
    }

    /// scipy.ndimage.minimum_filter1d(input, size, origin=origin, mode="nearest").
    private static func minFilter(_ input: [Double], size: Int, origin: Int) -> [Double] {
        let half = size / 2
        let lowerOffset = origin - half
        let upperOffset = origin + half
        let count = input.count
        var output = [Double](repeating: 0, count: count)
        for i in 0..<count {
            var value = Double.infinity
            for offset in lowerOffset...upperOffset {
                let index = min(max(i + offset, 0), count - 1)
                value = min(value, input[index])
            }
            output[i] = value
        }
        return output
    }

    /// scipy.ndimage.gaussian_filter1d(input, sigma, truncate=truncate, mode="nearest").
    private static func gaussianSmooth(_ input: [Double], sigma: Double, truncate: Double) -> [Double] {
        let radius = Int(truncate * sigma + 0.5)
        var kernel = [Double](repeating: 0, count: 2 * radius + 1)
        var total = 0.0
        for j in -radius...radius {
            let w = exp(-Double(j * j) / (2.0 * sigma * sigma))
            kernel[j + radius] = w
            total += w
        }
        for i in kernel.indices { kernel[i] /= total }
        let count = input.count
        var output = [Double](repeating: 0, count: count)
        for i in 0..<count {
            var sum = 0.0
            for j in -radius...radius {
                let index = min(max(i + j, 0), count - 1)
                sum += input[index] * kernel[j + radius]
            }
            output[i] = sum
        }
        return output
    }
}

public enum CaramelWAV {
    /// 48 kHz mono PCM-24 WAV bytes, the same format caramel.py writes.
    public static func pcm24(_ samples: [Float], rate: Int = 48000) -> Data {
        let channels: UInt16 = 1
        let bits: UInt16 = 24
        let bytesPerSample = 3
        let dataSize = samples.count * bytesPerSample
        var data = Data()
        data.reserveCapacity(44 + dataSize)
        func appendASCII(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
        func appendLE16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func appendLE32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }

        appendASCII("RIFF")
        appendLE32(UInt32(36 + dataSize))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE32(16)
        appendLE16(1) // PCM
        appendLE16(channels)
        appendLE32(UInt32(rate))
        appendLE32(UInt32(rate * Int(channels) * Int(bits / 8)))
        appendLE16(channels * bits / 8)
        appendLE16(bits)
        appendASCII("data")
        appendLE32(UInt32(dataSize))
        for sample in samples {
            let clamped = max(-1.0, min(1.0, Double(sample)))
            let value = Int32((clamped * 8_388_607.0).rounded())
            let u = UInt32(bitPattern: value)
            data.append(UInt8(u & 0xFF))
            data.append(UInt8((u >> 8) & 0xFF))
            data.append(UInt8((u >> 16) & 0xFF))
        }
        return data
    }
}
