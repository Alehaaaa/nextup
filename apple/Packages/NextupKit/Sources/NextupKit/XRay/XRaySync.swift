import Foundation

/// Lines a release of a movie up with Amazon's timeline using subtitle timing alone, so X-Ray works
/// with any copy: another language's subtitles, a PAL (25 fps) release, an edited TV cut, a version
/// with a different studio logo.
///
/// The model is `file = rate × amazon + offset`, with the offset allowed to change where footage was
/// cut or added. It works on cue start times only (never the words), so the file's subtitles can be in
/// any language:
/// 1. For each common frame-rate ratio, every pair of cue starts votes for an offset (100 ms bins).
///    The strongest peak wins. If no standard ratio fits, an odd one is scanned for.
/// 2. Least squares on the matched cues refines the line.
/// 3. Local windows vote for other offsets, and a Viterbi pass gives each cue the offset that explains
///    it, paying a penalty to switch, which finds the cuts.
///
/// Tested on 91 real subtitle files from OpenSubtitles for 15 movies, the scene shown was right
/// 99.5% of the time (80% with no sync).
public enum XRaySync {
    /// A subtitle cue in milliseconds.
    public struct Cue: Hashable, Sendable {
        public var start: Double
        public var end: Double
        public init(start: Double, end: Double) {
            self.start = start
            self.end = end
        }
    }

    public struct Segment: Hashable, Sendable {
        /// File time (ms) where this segment begins; the first starts at -infinity.
        public var fileStart: Double
        public var rate: Double
        public var offset: Double
    }

    public struct Timing: Hashable, Sendable {
        public enum Source: String, Sendable {
            /// Fitted to the file's subtitles.
            case subtitles
            /// Guessed from the file's length (spots PAL speed-up, assumes no offset).
            case runtime
        }

        public var segments: [Segment]
        /// Share of the file's cues that land on an Amazon cue.
        public var confidence: Double
        public var matched: Int
        public var source: Source
        /// The same share with the mapping shifted off by 7 to 32 s: what chance alone gives, since
        /// with lines every few seconds many land near one by luck.
        public var chance: Double = 0

        public static let identity = Timing(segments: [Segment(fileStart: -.infinity, rate: 1, offset: 0)],
                                            confidence: 0, matched: 0, source: .runtime)

        /// How far above chance the fit is: 0 is luck, 1 is every line.
        public var lift: Double { chance < 1 ? (confidence - chance) / (1 - chance) : 0 }

        /// Amazon time (seconds) for a file time (seconds).
        public func amazonTime(_ fileSeconds: Double) -> Double {
            let ms = fileSeconds * 1000
            var segment = segments[0]
            for candidate in segments where ms >= candidate.fileStart { segment = candidate }
            return (ms - segment.offset) / segment.rate / 1000
        }

        /// Good enough to trust over the runtime guess. On real releases the lift was 0.53 or more;
        /// another movie's subtitles reached 0.30 at most.
        public var isReliable: Bool { source == .subtitles && lift >= 0.4 && matched >= 10 }
    }

    static let ntsc = 24000.0 / 1001
    static let rates: [Double] = [1, ntsc / 25, 25 / ntsc, ntsc / 24, 24 / ntsc, 24.0 / 25, 25.0 / 24]
    static let fineRates: [Double] = (0...140).map { 0.93 + Double($0) * 0.001 }
    static let bin = 100.0           // ms
    static let maxOffset = 600_000.0 // ms
    static let wide = 2_400_000.0    // ms, for local windows (joined two-part subtitles, long cuts)
    static let tolerance = 400.0     // ms
    static let switchCost = 4

    // MARK: Inputs

    private static let nonSpeech = try! NSRegularExpression(pattern: #"^\s*(\[[^\]]*\]|\([^)]*\)|♪[^♪]*♪?|[♪♫\s-])+\s*$"#)

    /// True for cues that only describe sounds or music ("[door slams]", "♪ ♪").
    public static func isNonSpeech(_ text: String) -> Bool {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        if flat.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        return nonSpeech.firstMatch(in: flat, range: NSRange(flat.startIndex..., in: flat)) != nil
    }

    /// Spoken cues from parsed subtitles (seconds) as sorted millisecond cues.
    public static func speech(_ cues: [SubtitleCue]) -> [Cue] {
        cues.filter { $0.end > $0.start && !isNonSpeech($0.text) }
            .map { Cue(start: $0.start * 1000, end: $0.end * 1000) }
            .sorted { $0.start < $1.start }
    }

    // MARK: Fitting

    /// Without subtitles: if the file is shorter or longer by a frame-rate ratio, assume that speed-up.
    public static func estimate(fileDuration: Double, amazonRuntime: Double) -> Timing {
        guard fileDuration > 0, amazonRuntime > 0 else { return .identity }
        let ratio = fileDuration / amazonRuntime
        // Only speed-ups big enough to tell apart from a longer intro or credits.
        let rate = [1, ntsc / 25, 25 / ntsc, 24.0 / 25, 25.0 / 24].min { abs($0 - ratio) < abs($1 - ratio) } ?? 1
        let chosen = abs(rate - ratio) < 0.012 ? rate : 1
        return Timing(segments: [Segment(fileStart: -.infinity, rate: chosen, offset: 0)],
                      confidence: 0, matched: 0, source: .runtime)
    }

    /// Fits the file's spoken cues (ms) to Amazon's. Needs about a dozen cues; nil if too few.
    public static func sync(reference ref: [Cue], file tgt: [Cue], piecewise: Bool = true) -> Timing? {
        guard ref.count >= 10, tgt.count >= 10 else { return nil }
        guard var best = bestRateOffset(ref, tgt, rates) else { return nil }
        if Double(best.score) < 0.35 * Double(tgt.count),
           let fine = bestRateOffset(ref, tgt, fineRates), Double(fine.score) > Double(best.score) * 1.15 {
            best = fine
        }
        var rate = best.rate, offset = best.offset
        let standard = rates.contains(rate)
        for _ in 0..<3 {
            let pairs = matches(ref, tgt, rate: rate, offset: offset)
            guard pairs.count >= 10, let line = fit(pairs), abs(line.rate - rate) <= 0.003 else { break }
            rate = line.rate
            offset = line.offset
        }
        if standard {
            // A standard frame rate stays exact; over a short span the fit would let it drift.
            rate = rates.min { abs($0 - rate) < abs($1 - rate) } ?? rate
            let pairs = matches(ref, tgt, rate: rate, offset: offset)
            if !pairs.isEmpty { offset = median(pairs.map { $0.file - rate * $0.amazon }) }
        }
        var segments = [Segment(fileStart: -.infinity, rate: rate, offset: offset)]
        if piecewise, let pieces = piecewiseSegments(ref, tgt, rate: rate, offset: offset) { segments = pieces }

        let mapping = Timing(segments: segments, confidence: 0, matched: 0, source: .subtitles)
        var timing = mapping
        let starts = ref.map(\.start)
        func hits(shift: Double) -> Int {
            tgt.reduce(0) { count, cue in
                let amazon = mapping.amazonTime((cue.start + shift) / 1000) * 1000
                let index = lowerBound(starts, amazon)
                let hit = [index - 1, index].contains { starts.indices.contains($0) && abs(starts[$0] - amazon) * rate <= tolerance }
                return count + (hit ? 1 : 0)
            }
        }
        timing.matched = hits(shift: 0)
        timing.confidence = Double(timing.matched) / Double(tgt.count)
        let shifts: [Double] = [-31_700, -23_300, -17_900, -11_300, -7_100, 6_700, 12_100, 18_700, 24_100, 29_900]
        timing.chance = Double(shifts.reduce(0) { $0 + hits(shift: $1) }) / Double(shifts.count * tgt.count)
        return timing
    }

    // MARK: Steps

    struct Vote { var rate: Double; var offset: Double; var score: Int }

    static func bestRateOffset(_ ref: [Cue], _ tgt: [Cue], _ candidates: [Double]) -> Vote? {
        var best: Vote?
        for rate in candidates {
            guard let peak = vote(ref, tgt, rate: rate, low: -maxOffset, high: maxOffset) else { continue }
            if best == nil || peak.score > best!.score { best = Vote(rate: rate, offset: peak.offset, score: peak.score) }
        }
        return best
    }

    /// Histogram of `file − rate × amazon` start differences within [low, high]; the peak (3 bins wide).
    static func vote(_ ref: [Cue], _ tgt: [Cue], rate: Double, low: Double, high: Double) -> (offset: Double, score: Int)? {
        let scaled = ref.map { rate * $0.start }
        var histogram: [Int: Int] = [:]
        var first = 0
        for cue in tgt {
            let t = cue.start
            while first < scaled.count, t - scaled[first] > high { first += 1 }
            var j = first
            while j < scaled.count, t - scaled[j] >= low {
                histogram[Int(((t - scaled[j]) / bin).rounded()), default: 0] += 1
                j += 1
            }
        }
        var bestBin = 0, score = 0
        for b in histogram.keys {
            let s = (histogram[b - 1] ?? 0) + histogram[b]! + (histogram[b + 1] ?? 0)
            if s > score || (s == score && abs(b) < abs(bestBin)) { bestBin = b; score = s }
        }
        guard score > 0 else { return nil }
        let weighted = (-1...1).reduce(0.0) { $0 + Double((histogram[bestBin + $1] ?? 0) * (bestBin + $1)) } / Double(score)
        return (weighted * bin, score)
    }

    /// Nearest-neighbour pairs (amazon start, file start) within the tolerance.
    static func matches(_ ref: [Cue], _ tgt: [Cue], rate: Double, offset: Double) -> [(amazon: Double, file: Double)] {
        guard !ref.isEmpty else { return [] }
        let mapped = ref.map { rate * $0.start + offset }
        var out: [(amazon: Double, file: Double)] = []
        var j = 0
        for cue in tgt {
            let t = cue.start
            while j + 1 < mapped.count, mapped[j + 1] <= t { j += 1 }
            var k = j
            if j + 1 < mapped.count, abs(mapped[j + 1] - t) < abs(mapped[j] - t) { k = j + 1 }
            if abs(mapped[k] - t) <= tolerance { out.append((amazon: ref[k].start, file: t)) }
        }
        return out
    }

    static func fit(_ pairs: [(amazon: Double, file: Double)]) -> (rate: Double, offset: Double)? {
        let n = Double(pairs.count)
        guard pairs.count >= 2 else { return nil }
        // Centre the values first; milliseconds squared lose precision otherwise.
        let mx = pairs.reduce(0) { $0 + $1.amazon } / n, my = pairs.reduce(0) { $0 + $1.file } / n
        var sxx = 0.0, sxy = 0.0
        for p in pairs {
            sxx += (p.amazon - mx) * (p.amazon - mx)
            sxy += (p.amazon - mx) * (p.file - my)
        }
        guard sxx > 0 else { return nil }
        let rate = sxy / sxx
        return (rate, my - rate * mx)
    }

    /// Other offsets from local windows, then a Viterbi pass that gives each cue an offset
    /// (1 per cue that offset does not explain, `switchCost` per change).
    static func piecewiseSegments(_ ref: [Cue], _ tgt: [Cue], rate: Double, offset: Double,
                                  window: Int = 40, step: Int = 10) -> [Segment]? {
        var candidates = [offset]
        var i = 0
        while i < max(1, tgt.count - window / 2) {
            let slice = Array(tgt[i..<min(tgt.count, i + window)])
            if slice.count < 15 { break }
            if let peak = vote(ref, slice, rate: rate, low: offset - wide, high: offset + wide),
               Double(peak.score) >= 0.5 * Double(slice.count),
               candidates.allSatisfy({ abs($0 - peak.offset) > 300 }) {
                candidates.append(peak.offset)
            }
            i += step
        }
        guard candidates.count > 1 else { return nil }

        let scaled = ref.map { rate * $0.start }
        func hit(_ t: Double, _ o: Double) -> Bool {
            let index = lowerBound(scaled, t - o)
            return [index - 1, index].contains { scaled.indices.contains($0) && abs(scaled[$0] + o - t) <= tolerance }
        }
        let k = candidates.count
        var cost = candidates.map { hit(tgt[0].start, $0) ? 0 : 1 }
        var back: [[Int]] = []
        back.reserveCapacity(tgt.count)
        for cue in tgt.dropFirst() {
            let previousBest = cost.indices.min { cost[$0] < cost[$1] }!
            var next = [Int](repeating: 0, count: k), from = [Int](repeating: 0, count: k)
            for (index, o) in candidates.enumerated() {
                let stay = cost[index], change = cost[previousBest] + switchCost
                let (c, b) = stay <= change ? (stay, index) : (change, previousBest)
                next[index] = c + (hit(cue.start, o) ? 0 : 1)
                from[index] = b
            }
            cost = next
            back.append(from)
        }
        var state = cost.indices.min { cost[$0] < cost[$1] }!
        var states = [state]
        for from in back.reversed() {
            state = from[state]
            states.append(state)
        }
        states.reverse()

        var segments = [Segment(fileStart: -.infinity, rate: rate, offset: candidates[states[0]])]
        for index in 1..<tgt.count where states[index] != states[index - 1] {
            segments.append(Segment(fileStart: (tgt[index - 1].end + tgt[index].start) / 2, rate: rate,
                                    offset: candidates[states[index]]))
        }
        // Each segment's own matches settle its offset.
        for index in segments.indices {
            let start = segments[index].fileStart
            let end = index + 1 < segments.count ? segments[index + 1].fileStart : .infinity
            let span = tgt.filter { $0.start >= start && $0.start < end }
            let pairs = matches(ref, span, rate: rate, offset: segments[index].offset)
            if pairs.count >= 5 { segments[index].offset = median(pairs.map { $0.file - rate * $0.amazon }) }
        }
        return segments
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    static func lowerBound(_ values: [Double], _ target: Double) -> Int {
        var low = 0, high = values.count
        while low < high {
            let mid = (low + high) / 2
            if values[mid] < target { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

/// Collects the cues the player shows while it plays and refits now and then, so X-Ray follows the
/// file even when its subtitles are inside it (where they can't be read up front).
public struct XRayCueCollector: Sendable {
    public private(set) var cues: [XRaySync.Cue] = []
    private var starts = Set<Int>()
    private var lastFitCount = 0

    public init() {}

    /// Adds a cue (seconds) seen on screen. Returns true when it is new and spoken.
    @discardableResult
    public mutating func observe(start: Double, end: Double, text: String) -> Bool {
        guard end > start, !XRaySync.isNonSpeech(text) else { return false }
        let key = Int((start * 10).rounded())  // 100 ms
        guard starts.insert(key).inserted else { return false }
        let cue = XRaySync.Cue(start: start * 1000, end: end * 1000)
        let index = XRaySync.lowerBound(cues.map(\.start), cue.start)
        cues.insert(cue, at: index)
        return true
    }

    /// Refit at 12 cues, then whenever a quarter more have arrived (at least 8, at most 60 more).
    public var shouldRefit: Bool {
        let n = cues.count
        guard n >= 12 else { return false }
        if lastFitCount == 0 { return true }
        return n >= lastFitCount + max(8, min(lastFitCount / 4, 60))
    }

    public mutating func markFitted() { lastFitCount = cues.count }

    public mutating func reset() {
        cues = []
        starts = []
        lastFitCount = 0
    }
}
