import Accelerate
import Foundation

/// Who spoke each line of a meeting recorded with one microphone, told apart by voice on this iPhone.
///
/// While a turn's audio still exists its voice prints are taken in RAM (`add`), and the turn's lines join
/// the nearest running voice for the live view; a turn is labelled whole. At Stop, every turn's prints are
/// clustered together (`finish`) and every line is labelled again. Then every print and voice total is zeroed (`clear`).
/// Nothing biometric reaches disk: the meeting keeps only `Speaker 1`-style labels per line.
///
/// It abstains as the Mac does (`src/meeting/speakers/diarize/`): a line too short to judge, one where two
/// voices share the windows (overlap, a hand-off), or one whose best voice wins by too small a margin
/// stays unattributed, and a meeting with fewer than two voices of real length gets no labels at all.
///
/// One caller at a time: the controller adds lines in order while recording, then hands the diarizer to
/// one background task for `finish` once recording has stopped.
nonisolated final class MeetingDiarizer: @unchecked Sendable {
    struct Tuning: Sendable {
        /// A line with fewer voiced windows than this is too short to judge.
        var minWindows = 2
        /// The share of a line's windows its voice must win; less is overlap or a hand-off.
        var minShare: Float = 0.7
        /// How far the line's best voice must beat the next.
        var minMargin: Float = 0.08
        /// The least likeness to the voice a line is given.
        var minLikeness: Float = 0.2
        /// Live, in units of a voice's own spread over a line: a line this close to a running voice joins it.
        var liveJoinDistance: Float = 1.3
        /// Live: a line at least this far from every running voice may start a new one.
        var liveNewDistance: Float = 1.6
        /// Live: the nearest voice must beat the next by this much.
        var liveMarginDistance: Float = 0.5
        /// Live: a line whose windows spread more than this is two voices (overlap, a hand-off).
        var liveMaxSpread: Float = 1.7
        /// Live: a new voice needs a line of at least this many windows.
        var liveNewWindows = 3
        /// Final: groups of lines merge while they are at least this alike.
        var mergeLikeness: Float = 0.3
        /// A voice needs at least this much attributed speech (the Mac's `MIN_CLUSTER_SPEECH_MS`).
        var minVoiceMs = 8_000
        /// A voice needs at least this many lines to be clustered.
        var minVoiceLines = 2
        var maxLiveVoices = 8
        var maxVoices = 12
        /// The lines clustered at Stop; the rest are scored against the voices found.
        var maxClusteredLines = 320
    }

    /// The labels at Stop: each line's voice number (1 is the first heard), or nil where it abstained.
    struct Result: Equatable, Sendable {
        var voices: [Int: Int?] = [:]
        var voiceCount = 0
    }

    private struct Line {
        /// The meeting lines one turn of audio became.
        let segments: Range<Int>
        let startMs: Int
        let endMs: Int
        let prints: [MeetingVoicePrint]
    }

    private struct Voice {
        let total: MeetingVoicePrint
        var windows: Int
    }

    let tuning: Tuning
    private var lines: [Line] = []
    private var liveVoices: [Voice] = []
    private var stats = VoiceStandardizer(dimensions: SpectralVoiceEmbedder.dimensions)
    /// How prints vary within one clean line: the live yardstick, so early on, with one voice heard,
    /// lines are not compared by what sets them apart from each other alone.
    private var within = VoiceStandardizer(dimensions: SpectralVoiceEmbedder.dimensions)

    init(tuning: Tuning = Tuning()) {
        self.tuning = tuning
    }

    deinit {
        clear()
    }

    /// Prints held now, for tests: zero after `clear`.
    var heldPrints: Int { lines.reduce(0) { $0 + $1.prints.count } + liveVoices.count }

    /// Adds the lines `segments` of one turn and its prints, and returns their live voice number (1-based),
    /// or nil when it abstains.
    func add(segments: Range<Int>, startMs: Int, endMs: Int, prints: [MeetingVoicePrint]) -> Int? {
        let prints = prints.filter { $0.count == stats.dimensions }
        guard !prints.isEmpty else { return nil }
        lines.append(Line(segments: segments, startMs: startMs, endMs: endMs, prints: prints))
        for print in prints { stats.add(print.values) }
        guard prints.count >= tuning.minWindows else { return nil }

        let mean = VoiceVector.mean(prints.map(\.values))
        let clean = liveVoices.isEmpty || within.spread(of: prints.map(\.values), around: mean) <= tuning.liveMaxSpread
        if clean {
            for print in prints { within.add(vDSP.subtract(print.values, mean)) }
        }
        // The first voice needs no comparison.
        if liveVoices.isEmpty {
            guard prints.count >= tuning.liveNewWindows else { return nil }
            return startLiveVoice(prints)
        }
        guard clean else { return nil }

        let ranked = liveVoices.enumerated().map { index, voice in
            (index, within.distance(mean, VoiceVector.scaled(voice.total.values, 1 / Float(voice.windows))))
        }.sorted { $0.1 < $1.1 }
        let best = ranked[0]
        if best.1 <= tuning.liveJoinDistance {
            if ranked.count > 1, ranked[1].1 - best.1 < tuning.liveMarginDistance { return nil }
            for print in prints { liveVoices[best.0].total.add(print) }
            liveVoices[best.0].windows += prints.count
            return best.0 + 1
        }
        guard best.1 >= tuning.liveNewDistance, prints.count >= tuning.liveNewWindows,
              liveVoices.count < tuning.maxLiveVoices else { return nil }
        return startLiveVoice(prints)
    }

    private func startLiveVoice(_ prints: [MeetingVoicePrint]) -> Int {
        let total = MeetingVoicePrint([Float](repeating: 0, count: stats.dimensions))
        for print in prints { total.add(print) }
        liveVoices.append(Voice(total: total, windows: prints.count))
        return liveVoices.count
    }

    /// Clusters every line's prints together, labels every line again, and clears every print.
    func finish() -> Result {
        defer { clear() }
        guard lines.count >= 2 else { return Result(voices: Dictionary(uniqueKeysWithValues: lines.flatMap(\.segments).map { ($0, nil) })) }
        let windows = lines.map { $0.prints.map(stats.unit) }
        let vectors = windows.map(VoiceVector.unitMean)

        // Clean lines of real length are clustered; the purest and longest first when there are many.
        var candidates = lines.indices.filter {
            windows[$0].count >= tuning.minWindows && coherence(windows[$0], vectors[$0]) >= tuning.minShare
        }
        if candidates.count > tuning.maxClusteredLines {
            candidates = Array(candidates.sorted { windows[$0].count > windows[$1].count }.prefix(tuning.maxClusteredLines))
        }
        let groups = Self.averageLinkage(
            candidates.map { vectors[$0] }, stopBelow: tuning.mergeLikeness, maxGroups: tuning.maxVoices
        ).filter { $0.count >= tuning.minVoiceLines }
        let centroids = groups.map { group in VoiceVector.unitMean(group.map { vectors[candidates[$0]] }) }

        var assigned = lines.indices.map { attribute(windows[$0], vectors[$0], to: centroids) }
        var speechMs = [Int](repeating: 0, count: centroids.count)
        for (index, voice) in assigned.enumerated() {
            if let voice { speechMs[voice] += lines[index].endMs - lines[index].startMs }
        }
        let kept = Set(speechMs.indices.filter { speechMs[$0] >= tuning.minVoiceMs })
        if kept.count < 2 {
            assigned = assigned.map { _ in nil }
        } else {
            assigned = assigned.map { $0.flatMap { kept.contains($0) ? $0 : nil } }
        }

        // Voices are numbered in the order they are first heard.
        var numbers: [Int: Int] = [:]
        for voice in assigned.compactMap({ $0 }) where numbers[voice] == nil {
            numbers[voice] = numbers.count + 1
        }
        var result = Result(voiceCount: numbers.count)
        for (index, voice) in assigned.enumerated() {
            for segment in lines[index].segments { result.voices[segment] = voice.flatMap { numbers[$0] } }
        }
        return result
    }

    /// Zeroes and drops every print and running voice.
    func clear() {
        for line in lines { line.prints.forEach { $0.zeroize() } }
        for voice in liveVoices { voice.total.zeroize() }
        lines.removeAll()
        liveVoices.removeAll()
        stats.clear()
        within.clear()
    }

    // MARK: Scoring

    /// The voice a line belongs to, or nil when it abstains: too short, a low margin, or windows split
    /// between voices (overlap or a hand-off).
    private func attribute(_ windows: [[Float]], _ line: [Float], to centroids: [[Float]]) -> Int? {
        guard windows.count >= tuning.minWindows, !centroids.isEmpty else { return nil }
        let ranked = centroids.enumerated().map { ($0.offset, VoiceVector.dot(line, $0.element)) }.sorted { $0.1 > $1.1 }
        let best = ranked[0]
        guard best.1 >= tuning.minLikeness else { return nil }
        if ranked.count > 1, best.1 - ranked[1].1 < tuning.minMargin { return nil }
        guard share(windows, of: best.0, among: centroids) >= tuning.minShare else { return nil }
        return best.0
    }

    /// The share of `windows` whose nearest centroid is `voice`.
    private func share(_ windows: [[Float]], of voice: Int, among centroids: [[Float]]) -> Float {
        guard !windows.isEmpty, centroids.count > 1 else { return 1 }
        let votes = windows.filter { window in
            let likeness = centroids.map { VoiceVector.dot(window, $0) }
            return likeness.indices.max { likeness[$0] < likeness[$1] } == voice
        }.count
        return Float(votes) / Float(windows.count)
    }

    /// The share of `windows` that look like the line as a whole: low when two voices share it.
    private func coherence(_ windows: [[Float]], _ line: [Float]) -> Float {
        guard !windows.isEmpty else { return 0 }
        return Float(windows.filter { VoiceVector.dot($0, line) >= tuning.mergeLikeness }.count) / Float(windows.count)
    }

    /// Average-linkage clustering of unit vectors by likeness (cosine), merging while the closest groups are
    /// at least `stopBelow` alike, and past that while there are more than `maxGroups`.
    static func averageLinkage(_ vectors: [[Float]], stopBelow: Float, maxGroups: Int) -> [[Int]] {
        var groups = vectors.indices.map { [$0] }
        guard groups.count > 1 else { return groups }
        var likeness = vectors.map { a in vectors.map { b in VoiceVector.dot(a, b) } }
        var alive = [Bool](repeating: true, count: groups.count)
        var remaining = groups.count
        while remaining > 1 {
            var best: (Int, Int, Float)?
            for i in groups.indices where alive[i] {
                for j in (i + 1)..<groups.count where alive[j] && (best == nil || likeness[i][j] > best!.2) {
                    best = (i, j, likeness[i][j])
                }
            }
            guard let (i, j, score) = best, score >= stopBelow || remaining > maxGroups else { break }
            let (ni, nj) = (Float(groups[i].count), Float(groups[j].count))
            for k in groups.indices where alive[k] && k != i && k != j {
                let merged = (ni * likeness[i][k] + nj * likeness[j][k]) / (ni + nj)
                likeness[i][k] = merged
                likeness[k][i] = merged
            }
            groups[i] += groups[j]
            groups[j] = []
            alive[j] = false
            remaining -= 1
        }
        return groups.indices.filter { alive[$0] }.map { groups[$0] }
    }
}

/// Per-dimension running mean and spread of every print so far, so a print is compared by how it differs
/// from this meeting's room and microphone (the Mac's channel debiasing), not by what all voices share.
nonisolated struct VoiceStandardizer {
    let dimensions: Int
    private var count = 0
    private var mean: [Float]
    private var squares: [Float]

    init(dimensions: Int) {
        self.dimensions = dimensions
        mean = [Float](repeating: 0, count: dimensions)
        squares = [Float](repeating: 0, count: dimensions)
    }

    mutating func add(_ values: [Float]) {
        guard values.count == dimensions else { return }
        count += 1
        for index in 0..<dimensions {
            let delta = values[index] - mean[index]
            mean[index] += delta / Float(count)
            squares[index] += delta * (values[index] - mean[index])
        }
    }

    /// `values` standardized and scaled to length 1.
    func unit(_ print: MeetingVoicePrint) -> [Float] { unit(print.values) }

    func unit(_ values: [Float]) -> [Float] {
        guard values.count == dimensions else { return [Float](repeating: 0, count: dimensions) }
        var out = [Float](repeating: 0, count: dimensions)
        for index in 0..<dimensions {
            let spread = count > 1 ? (squares[index] / Float(count - 1)).squareRoot() : 1
            out[index] = (values[index] - mean[index]) / max(spread, 1e-4)
        }
        return VoiceVector.unit(out)
    }

    /// The root-mean-square difference of `a` and `b`, each dimension in units of its spread.
    func distance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == dimensions, b.count == dimensions else { return .infinity }
        var sum: Float = 0
        for index in 0..<dimensions {
            let z = (a[index] - b[index]) / spread(index)
            sum += z * z
        }
        return (sum / Float(dimensions)).squareRoot()
    }

    /// How far `values` lie from `center` on average, in the same units: about 1 for one voice.
    func spread(of values: [[Float]], around center: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        let squares = values.reduce(Float(0)) { total, value in
            let d = distance(value, center)
            return total + d * d
        }
        return (squares / Float(values.count)).squareRoot()
    }

    private func spread(_ index: Int) -> Float {
        max(count > 1 ? (squares[index] / Float(count - 1)).squareRoot() : 1, 1e-4)
    }

    mutating func clear() {
        count = 0
        for index in 0..<dimensions {
            mean[index] = 0
            squares[index] = 0
        }
    }
}

nonisolated enum VoiceVector {
    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        a.count == b.count ? vDSP.dot(a, b) : 0
    }

    static func unit(_ values: [Float]) -> [Float] {
        let length = vDSP.sumOfSquares(values).squareRoot()
        return length > 0 ? vDSP.divide(values, length) : values
    }

    static func scaled(_ values: [Float], _ factor: Float) -> [Float] {
        vDSP.multiply(factor, values)
    }

    static func mean(_ vectors: [[Float]]) -> [Float] {
        guard var sum = vectors.first else { return [] }
        for vector in vectors.dropFirst() where vector.count == sum.count { vDSP.add(sum, vector, result: &sum) }
        return vDSP.divide(sum, Float(vectors.count))
    }

    static func unitMean(_ vectors: [[Float]]) -> [Float] {
        guard var sum = vectors.first else { return [] }
        for vector in vectors.dropFirst() where vector.count == sum.count { vDSP.add(sum, vector, result: &sum) }
        return unit(sum)
    }
}
