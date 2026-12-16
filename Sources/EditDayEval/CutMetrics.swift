import Foundation

/// Time-range arithmetic shared by the cut metrics.
public enum RangeMath {
    /// Clamped to `[0, limit]` (when given), sorted, merged when overlapping or touching; empty ranges dropped.
    public static func normalized(_ ranges: [ClosedRange<Double>], limit: Double? = nil) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        for r in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let lo = max(0, r.lowerBound), hi = min(limit ?? .infinity, r.upperBound)
            guard hi > lo else { continue }
            if let last = out.last, lo <= last.upperBound { out[out.count - 1] = last.lowerBound...max(last.upperBound, hi) } else { out.append(lo...hi) }
        }
        return out
    }

    public static func total(_ ranges: [ClosedRange<Double>]) -> Double {
        ranges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }

    /// Total overlap of two normalized lists.
    public static func intersection(_ a: [ClosedRange<Double>], _ b: [ClosedRange<Double>]) -> Double {
        var i = 0, j = 0, sum = 0.0
        while i < a.count, j < b.count {
            sum += max(0, min(a[i].upperBound, b[j].upperBound) - max(a[i].lowerBound, b[j].lowerBound))
            if a[i].upperBound < b[j].upperBound { i += 1 } else { j += 1 }
        }
        return sum
    }
}

public struct CutReport: Codable, Sendable, Equatable {
    public var source: String
    public var duration: Double
    public var oursKept: Double
    public var refKept: Double
    public var intersection: Double
    public var iou: Double
    public var precision: Double
    public var recall: Double
    /// Edit words with no raw match (a different take), from the reference file.
    public var unmatchedEditWords: Int?
    /// True when the project had no cuts, so the whole source counted as kept.
    public var wholeSource: Bool

    public init(source: String, duration: Double, oursKept: Double, refKept: Double, intersection: Double, iou: Double,
                precision: Double, recall: Double, unmatchedEditWords: Int? = nil, wholeSource: Bool = false) {
        self.source = source; self.duration = duration; self.oursKept = oursKept; self.refKept = refKept
        self.intersection = intersection; self.iou = iou; self.precision = precision; self.recall = recall
        self.unmatchedEditWords = unmatchedEditWords; self.wholeSource = wholeSource
    }
}

/// Our kept ranges vs the reference kept ranges, both in raw source time over `[0, duration]`.
public enum CutAgreement {
    public static func compute(ours: [ClosedRange<Double>], reference: [ClosedRange<Double>], duration: Double,
                               source: String = "", unmatchedEditWords: Int? = nil, wholeSource: Bool = false) -> CutReport {
        let a = RangeMath.normalized(ours, limit: duration), b = RangeMath.normalized(reference, limit: duration)
        let ta = RangeMath.total(a), tb = RangeMath.total(b)
        let inter = RangeMath.intersection(a, b)
        let union = ta + tb - inter
        return CutReport(
            source: source, duration: duration, oursKept: ta, refKept: tb, intersection: inter,
            iou: union > 0 ? inter / union : 1, precision: ta > 0 ? inter / ta : 0, recall: tb > 0 ? inter / tb : 0,
            unmatchedEditWords: unmatchedEditWords, wholeSource: wholeSource)
    }
}

/// `<ref>/cuts.ref.json`.
public struct CutsReference: Codable, Sendable, Equatable {
    public var source: String
    public var kept: [[Double]]
    public var unmatchedEditWords: Int?
    public var note: String?

    public init(source: String, kept: [[Double]], unmatchedEditWords: Int? = nil, note: String? = nil) {
        self.source = source; self.kept = kept; self.unmatchedEditWords = unmatchedEditWords; self.note = note
    }

    public var ranges: [ClosedRange<Double>] {
        kept.compactMap { $0.count == 2 && $0[1] >= $0[0] ? $0[0]...$0[1] : nil }
    }
}

public struct LoudnessReport: Codable, Sendable, Equatable {
    public var inputLUFS: Double
    public var inputTruePeak: Double?
    public var outputLUFS: Double
    public var outputTruePeak: Double
    public var targetLUFS: Double
    public var tolerance: Double
    public var ceilingDBTP: Double
    public var gainDB: Double?
    public var inRange: Bool
    public var peakOK: Bool
    public var notQuieter: Bool
    public var pass: Bool { inRange && peakOK && notQuieter }
    /// Which file the output numbers came from.
    public var file: String?

    public init(inputLUFS: Double, inputTruePeak: Double? = nil, outputLUFS: Double, outputTruePeak: Double,
                targetLUFS: Double, tolerance: Double, ceilingDBTP: Double, gainDB: Double? = nil, inRange: Bool,
                peakOK: Bool, notQuieter: Bool, file: String? = nil) {
        self.inputLUFS = inputLUFS; self.inputTruePeak = inputTruePeak; self.outputLUFS = outputLUFS
        self.outputTruePeak = outputTruePeak; self.targetLUFS = targetLUFS; self.tolerance = tolerance
        self.ceilingDBTP = ceilingDBTP; self.gainDB = gainDB; self.inRange = inRange; self.peakOK = peakOK
        self.notQuieter = notQuieter; self.file = file
    }
}

/// Pass/fail rules: output within target ± 1 LU, true peak ≤ ceiling, output not quieter than the input (0.1 LU slack).
/// When the input is already above target the exporter keeps the level (gain 0) and only limits peaks, which can
/// lower integrated loudness a little: then output ≥ input − 0.5 LU counts as not quieter.
public enum LoudnessCheck {
    public static func evaluate(inputLUFS: Double, inputTruePeak: Double? = nil, outputLUFS: Double, outputTruePeak: Double,
                                targetLUFS: Double = -14, tolerance: Double = 1, ceilingDBTP: Double = -1,
                                gainDB: Double? = nil, file: String? = nil) -> LoudnessReport {
        LoudnessReport(
            inputLUFS: inputLUFS, inputTruePeak: inputTruePeak, outputLUFS: outputLUFS, outputTruePeak: outputTruePeak,
            targetLUFS: targetLUFS, tolerance: tolerance, ceilingDBTP: ceilingDBTP, gainDB: gainDB,
            inRange: abs(outputLUFS - targetLUFS) <= tolerance, peakOK: outputTruePeak <= ceilingDBTP,
            notQuieter: outputLUFS >= inputLUFS - (inputLUFS > targetLUFS ? 0.5 : 0.1), file: file)
    }
}
