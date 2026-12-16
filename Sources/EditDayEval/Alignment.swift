import EditDayCore
import Foundation

public enum Normalize {
    /// Tokenizes items with `normalize` (default `TextNormalizer.normalize`). Items may contain several words, and a
    /// word may normalize to several space-joined tokens ("one—two"); every resulting token is kept, empties dropped.
    public static func tokens(_ items: [String],
                              _ normalize: @Sendable (String) -> String = { TextNormalizer.normalize($0) }) -> [String] {
        items.flatMap { $0.split(whereSeparator: \.isWhitespace) }
            .flatMap { normalize(String($0)).split(separator: " ").map(String.init) }
    }
}

public enum AlignOp: UInt8, Sendable { case match, substitution, deletion, insertion }

public struct AlignStep: Sendable, Equatable {
    public var op: AlignOp
    /// Index into reference (nil for insertion) and hypothesis (nil for deletion).
    public var ref: Int?
    public var hyp: Int?
}

public enum Alignment {
    /// Levenshtein alignment (unit costs). Ties prefer match/substitution, then deletion, then insertion.
    public static func align(_ ref: [String], _ hyp: [String]) -> [AlignStep] {
        let n = ref.count, m = hyp.count
        var prev = [Int32](repeating: 0, count: m + 1)
        var cur = prev
        var back = [UInt8](repeating: 0, count: (n + 1) * (m + 1))
        let w = m + 1
        for j in 0...m { prev[j] = Int32(j); if j > 0 { back[j] = AlignOp.insertion.rawValue } }
        if n > 0 {
            for i in 1...n {
                cur[0] = Int32(i); back[i * w] = AlignOp.deletion.rawValue
                for j in 0..<m {
                    let eq = ref[i - 1] == hyp[j]
                    let diag = prev[j] + (eq ? 0 : 1)
                    let del = prev[j + 1] + 1
                    let ins = cur[j] + 1
                    var best = diag, op = eq ? AlignOp.match : .substitution
                    if del < best { best = del; op = .deletion }
                    if ins < best { best = ins; op = .insertion }
                    cur[j + 1] = best
                    back[i * w + j + 1] = op.rawValue
                }
                swap(&prev, &cur)
            }
        }
        var steps: [AlignStep] = []
        var i = n, j = m
        while i > 0 || j > 0 {
            let op = AlignOp(rawValue: back[i * w + j]) ?? .match
            switch op {
            case .match, .substitution:
                steps.append(AlignStep(op: op, ref: i - 1, hyp: j - 1)); i -= 1; j -= 1
            case .deletion:
                steps.append(AlignStep(op: op, ref: i - 1, hyp: nil)); i -= 1
            case .insertion:
                steps.append(AlignStep(op: op, ref: nil, hyp: j - 1)); j -= 1
            }
        }
        return steps.reversed()
    }
}
