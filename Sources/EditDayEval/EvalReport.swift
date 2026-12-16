import Foundation

public struct EngineRow: Codable, Sendable, Equatable {
    public var engine: String
    public var words: Int
    public var werRaw: Double
    public var werCorrected: Double?
    /// Percent of reference term occurrences recognized correctly (raw output), nil without terms.
    public var termAccuracyPercent: Double?
    public var terms: [TermScore]
    public var topSubstitutions: [SubstitutionCount]

    public init(engine: String, words: Int, werRaw: Double, werCorrected: Double? = nil, termAccuracyPercent: Double? = nil,
                terms: [TermScore] = [], topSubstitutions: [SubstitutionCount] = []) {
        self.engine = engine; self.words = words; self.werRaw = werRaw; self.werCorrected = werCorrected
        self.termAccuracyPercent = termAccuracyPercent; self.terms = terms; self.topSubstitutions = topSubstitutions
    }
}

public struct EvalReport: Codable, Sendable, Equatable {
    public var reference: String
    public var engines: [EngineRow]
    public var captions: CaptionReport?
    public var loudness: LoudnessReport?
    public var cuts: CutReport?
    public var safeZones: SafeZoneReport?
    public var cutawayTiming: CutawayTimingReport?
    public var broll: BrollReport?

    public init(reference: String, engines: [EngineRow], captions: CaptionReport? = nil,
                loudness: LoudnessReport? = nil, cuts: CutReport? = nil, safeZones: SafeZoneReport? = nil,
                cutawayTiming: CutawayTimingReport? = nil, broll: BrollReport? = nil) {
        self.reference = reference; self.engines = engines; self.captions = captions
        self.loudness = loudness; self.cuts = cuts
        self.safeZones = safeZones
        self.cutawayTiming = cutawayTiming; self.broll = broll
    }

    /// Engine with the lowest corrected (else raw) WER.
    public var best: EngineRow? { engines.min { ($0.werCorrected ?? $0.werRaw) < ($1.werCorrected ?? $1.werRaw) } }
}

public enum EvalReportWriter {
    public static func write(_ report: EvalReport, markdownTo: URL, jsonTo: URL) throws {
        let fm = FileManager.default
        for url in [markdownTo, jsonTo] { try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
        try Data(markdown(report).utf8).write(to: markdownTo, options: .atomic)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(report).write(to: jsonTo, options: .atomic)
    }

    static func pct(_ x: Double?) -> String { x.map { String(format: "%.1f%%", $0 * 100) } ?? "-" }

    public static func markdown(_ r: EvalReport) -> String {
        var l: [String] = ["# Eval report", "", "Reference: \(r.reference)", ""]
        l += ["| Engine | Words | WER raw | WER corrected | Term accuracy |", "|---|---:|---:|---:|---:|"]
        for e in r.engines {
            let t = e.termAccuracyPercent.map { String(format: "%.0f%%", $0) } ?? "-"
            l.append("| \(e.engine) | \(e.words) | \(pct(e.werRaw)) | \(pct(e.werCorrected)) | \(t) |")
        }
        if let x = r.loudness {
            func f(_ v: Double) -> String { String(format: "%.1f", v) }
            l += ["", "Loudness: \(x.pass ? "PASS" : "FAIL")",
                  "- out \(f(x.outputLUFS)) LUFS / \(f(x.outputTruePeak)) dBTP vs in \(f(x.inputLUFS)) LUFS (target \(f(x.targetLUFS)) ±\(f(x.tolerance)), TP ≤ \(f(x.ceilingDBTP)))",
                  "- in range \(x.inRange ? "ok" : "FAIL"), peak \(x.peakOK ? "ok" : "FAIL"), not quieter \(x.notQuieter ? "ok" : "FAIL")"]
        }
        if let c = r.cuts {
            l += ["", "Cuts (vs reference, raw time over \(String(format: "%.1f", c.duration)) s):",
                  "- IoU \(pct(c.iou)), precision \(pct(c.precision)), recall \(pct(c.recall)); kept ours \(String(format: "%.1f", c.oursKept)) s"
                  + (c.wholeSource ? " (no cuts: whole source)" : "") + ", ref \(String(format: "%.1f", c.refKept)) s"
                  + (c.unmatchedEditWords.map { ", \($0) edit words unmatched" } ?? "")]
        }
        if let s = r.safeZones { l += s.markdownLines() }
        if let t = r.cutawayTiming { l += t.markdownLines }
        if let b = r.broll { l += b.markdownLines }
        if let b = r.best, !b.topSubstitutions.isEmpty {
            l += ["", "Top substitutions (\(b.engine), ref -> hyp):"]
            l += b.topSubstitutions.prefix(10).map { "- \($0.ref) -> \($0.hyp) x\($0.count)" }
        }
        if let c = r.captions {
            func h(_ s: CardStats) -> String { "cards \(s.cards), mean \(String(format: "%.2f", s.meanWords)) words, hist(1/2/3/4+) \(s.histogram.map(String.init).joined(separator: "/")), oversize \(pct(s.oversizeShare))" }
            l += ["", "Captions:", "- ref: \(h(c.reference))", "- ours: \(h(c.ours))",
                  "- boundary P \(pct(c.boundaryPrecision)) R \(pct(c.boundaryRecall)) F1 \(pct(c.boundaryF1)) (\(c.matchedBoundaries) of \(c.refBoundaries) ref / \(c.ourBoundaries) ours)"]
        }
        return l.joined(separator: "\n") + "\n"
    }
}
