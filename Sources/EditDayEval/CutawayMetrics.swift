import EditDayCore
import Foundation

/// A stretch of a reference edit with no face on screen (our proxy for a cutaway), in edit seconds.
public struct FaceAbsentRun: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double
    public init(start: Double, end: Double) { self.start = start; self.end = end }
}

/// `cutaways.ref.json`: the face-absent runs of a reference `edit.mov`.
public struct CutawaysReference: Codable, Sendable, Equatable {
    public var fps: Double
    public var minDuration: Double
    public var duration: Double
    public var runs: [FaceAbsentRun]

    public init(fps: Double, minDuration: Double, duration: Double, runs: [FaceAbsentRun]) {
        self.fps = fps; self.minDuration = minDuration; self.duration = duration; self.runs = runs
    }

    /// The gaps between `present` spans that last at least `minDuration`.
    public static func absentRuns(present: [ClosedRange<Double>], duration: Double, minDuration: Double) -> [FaceAbsentRun] {
        var out: [FaceAbsentRun] = [], cursor = 0.0
        func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }
        for span in present.sorted(by: { $0.lowerBound < $1.lowerBound }) + [duration...duration] {
            let gapEnd = min(span.lowerBound, duration)
            if gapEnd - cursor >= minDuration - 1e-9 { out.append(FaceAbsentRun(start: round2(cursor), end: round2(gapEnd))) }
            cursor = max(cursor, span.upperBound)
        }
        return out
    }
}

public struct CutawayTimingReport: Codable, Sendable, Equatable {
    public var refRuns: Int
    /// Runs whose caption words align with at least one of our words; only these count towards recall.
    public var mappedRuns: Int
    public var hitRuns: Int
    public var cutaways: Int
    public var hitCutaways: Int
    public var recall: Double?
    public var precision: Double?

    public var markdownLines: [String] {
        func pct(_ x: Double?) -> String { x.map { String(format: "%.0f%%", $0 * 100) } ?? "-" }
        if refRuns == 0 { return ["", "Cutaway timing: not scorable, a face is visible throughout the reference edit (0 face-absent runs)"] }
        return ["", "Cutaway timing (face-absent runs, informational):",
                "- recall \(pct(recall)) (\(hitRuns) of \(mappedRuns) mapped runs; \(refRuns) runs in the edit), precision \(pct(precision)) (\(hitCutaways) of \(cutaways) cutaways)"]
    }
}

public enum CutawayMetrics {
    /// `ourWords`: kept words with their `words.json` index, in output order. `ourCutaways`: word-index ranges under
    /// each of our cutaways. A run and a cutaway match when their word ranges intersect.
    public static func compute(runs: [FaceAbsentRun], refCards: [CaptionCard], ourWords: [(index: Int, text: String)],
                               ourCutaways: [ClosedRange<Int>],
                               normalize: @Sendable (String) -> String = { TextNormalizer.normalize($0) }) -> CutawayTimingReport {
        var ref: [(token: String, time: Double)] = []
        for card in refCards {
            let tokens = Normalize.tokens([card.text], normalize)
            let dt = (card.end - card.start) / Double(max(1, tokens.count))
            for (i, t) in tokens.enumerated() { ref.append((t, card.start + (Double(i) + 0.5) * dt)) }
        }
        var hyp: [(token: String, word: Int)] = []
        for w in ourWords {
            for t in Normalize.tokens([w.text], normalize) { hyp.append((t, w.index)) }
        }
        var wordAt: [Int: Int] = [:]
        for step in Alignment.align(ref.map(\.token), hyp.map(\.token)) where step.op == .match {
            if let r = step.ref, let h = step.hyp { wordAt[r] = hyp[h].word }
        }
        var ranges: [ClosedRange<Int>] = []
        for run in runs {
            let words = ref.indices.filter { ref[$0].time >= run.start && ref[$0].time < run.end }.compactMap { wordAt[$0] }
            if let lo = words.min(), let hi = words.max() { ranges.append(lo...hi) }
        }
        let hitRuns = ranges.filter { r in ourCutaways.contains { $0.overlaps(r) } }.count
        let hitCutaways = ourCutaways.filter { c in ranges.contains { $0.overlaps(c) } }.count
        return CutawayTimingReport(
            refRuns: runs.count, mappedRuns: ranges.count, hitRuns: hitRuns, cutaways: ourCutaways.count, hitCutaways: hitCutaways,
            recall: ranges.isEmpty ? nil : Double(hitRuns) / Double(ranges.count),
            precision: ourCutaways.isEmpty || ranges.isEmpty ? nil : Double(hitCutaways) / Double(ourCutaways.count))
    }
}

public struct BrollReport: Codable, Sendable, Equatable {
    public var edit: String
    public var indexedFiles: Int
    public var frames: Int
    public var nonFaceSeconds: Int
    public var matchedSeconds: Int
    /// matchedSeconds / nonFaceSeconds.
    public var matchedShare: Double?
    /// Matched frames with OCR text, each used as a search query.
    public var queries: Int
    public var skippedNoText: Int
    public var hitsAt3: Int
    public var recallAt3: Double?

    public init(edit: String, indexedFiles: Int, frames: Int, nonFaceSeconds: Int, matchedSeconds: Int, queries: Int,
                skippedNoText: Int, hitsAt3: Int) {
        self.edit = edit; self.indexedFiles = indexedFiles; self.frames = frames
        self.nonFaceSeconds = nonFaceSeconds; self.matchedSeconds = matchedSeconds
        self.queries = queries; self.skippedNoText = skippedNoText; self.hitsAt3 = hitsAt3
        matchedShare = nonFaceSeconds > 0 ? Double(matchedSeconds) / Double(nonFaceSeconds) : nil
        recallAt3 = queries > 0 ? Double(hitsAt3) / Double(queries) : nil
    }

    public var markdownLines: [String] {
        func pct(_ x: Double?) -> String { x.map { String(format: "%.0f%%", $0 * 100) } ?? "-" }
        return ["", "B-roll match (\(indexedFiles) footage files):",
                "- matched \(matchedSeconds) of \(nonFaceSeconds) non-face seconds (\(pct(matchedShare))), dHash Hamming ≤ 10",
                "- eday broll recall@3 \(pct(recallAt3)) (\(hitsAt3) of \(queries) queries; \(skippedNoText) matched frames had no OCR text)"]
    }
}
