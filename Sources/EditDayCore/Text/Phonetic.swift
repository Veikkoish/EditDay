import Foundation

/// Small string-similarity helpers for transcript correction.
enum Phonetic {
    /// Metaphone-lite consonant skeleton: vowels (incl. leading ones), h, w, y dropped; voiced/voiceless
    /// pairs merged; doubles collapsed. "kai", "ki", "key" → "k"; "isim", "esim", "e sim" → "sm".
    static func key(_ word: String) -> String {
        let s = Array(word.lowercased().filter(\.isLetter))
        var out: [Character] = []
        var i = 0
        func emit(_ c: Character) { if out.last != c { out.append(c) } }
        while i < s.count {
            let c = s[i]
            let next: Character? = i + 1 < s.count ? s[i + 1] : nil
            switch c {
            case "a", "e", "i", "o", "u", "y", "h", "w": break
            case "p" where next == "h": emit("f"); i += 1
            case "c" where next == "k": emit("k"); i += 1
            case "s" where next == "h", "c" where next == "h": emit("x"); i += 1
            case "t" where next == "h": emit("0"); i += 1
            case "c": emit(next.map { "eiy".contains($0) } == true ? "s" : "k")
            case "q", "g": emit("k")
            case "z": emit("s")
            case "v": emit("f")
            case "b": emit("p")
            case "d": emit("t")
            case "x": emit("k"); emit("s")
            default: emit(c)
            }
            i += 1
        }
        return String(out)
    }

    /// Levenshtein distance over characters.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var prev = Array(0...y.count)
        var cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return prev[y.count]
    }

    /// 1 − distance / longer length, in 0…1.
    static func editSimilarity(_ a: String, _ b: String) -> Double {
        let longest = max(a.count, b.count)
        guard longest > 0 else { return 1 }
        return 1 - Double(editDistance(a, b)) / Double(longest)
    }

    /// Similarity in 0…1: edit similarity, raised to 0.8 when the phonetic skeletons match and the
    /// spellings are not unrelated (edit similarity ≥ 0.3; short words like "with"/"the" share skeletons).
    static func similarity(_ a: String, _ b: String) -> Double {
        let edit = editSimilarity(a, b)
        let ka = key(a)
        if edit >= 0.3, !ka.isEmpty, ka == key(b) { return max(edit, 0.8) }
        return edit
    }

    /// Phonetically or orthographically close enough for a vocabulary-term fix.
    static func isClose(_ a: String, _ b: String) -> Bool { similarity(a, b) >= 0.6 }
}

/// Global token alignment (Needleman–Wunsch) with phonetic/edit substitution cost.
enum TokenAligner {
    enum Pair: Equatable { case both(Int, Int), onlyA(Int), onlyB(Int) }

    static let gapCost: Float = 1
    /// Cells above this are not aligned (memory guard: 1 byte of traceback per cell).
    static let maxCells = 16_000_000

    /// Substitution cost: 0 for equal, 3·(1 − similarity) for similar words (≤ 1.5), and 3 for words with
    /// similarity < 0.5, i.e. more than two gaps, so divergent text becomes gaps instead of forced substitutions.
    static func substitutionCost(_ a: String, _ b: String) -> Float {
        if a == b { return 0 }
        let sim = Phonetic.similarity(a, b)
        return sim < 0.5 ? 3 : Float(3 * (1 - sim))
    }

    /// Returns nil if the problem is too large. With `freeEndsInB` (fitting alignment) all of `a` is aligned
    /// but leading/trailing gaps in `b` are free, so a short run can land anywhere in a long script.
    static func align(_ a: [String], _ b: [String], freeEndsInB: Bool = false) -> [Pair]? {
        let n = a.count, m = b.count
        guard (n + 1) * (m + 1) <= maxCells else { return nil }
        // Intern tokens so substitution costs are computed once per distinct pair (lazily, NaN = unknown).
        var idsA: [String: Int] = [:], idsB: [String: Int] = [:]
        let ia = a.map { t in idsA[t] ?? { idsA[t] = idsA.count; return idsA.count - 1 }() }
        let ib = b.map { t in idsB[t] ?? { idsB[t] = idsB.count; return idsB.count - 1 }() }
        var wordsA = [String](repeating: "", count: idsA.count), wordsB = [String](repeating: "", count: idsB.count)
        for (w, id) in idsA { wordsA[id] = w }
        for (w, id) in idsB { wordsB[id] = w }
        let ub = idsB.count
        var costs = [Float](repeating: .nan, count: idsA.count * ub)
        // Traceback: 0 diag, 1 up (a only), 2 left (b only).
        var trace = [UInt8](repeating: 0, count: (n + 1) * (m + 1))
        var prev = [Float](repeating: 0, count: m + 1)
        var cur = [Float](repeating: 0, count: m + 1)
        for j in 0...m { prev[j] = freeEndsInB ? 0 : Float(j) * gapCost; trace[j] = 2 }
        for i in 1...max(n, 1) where n > 0 {
            cur[0] = Float(i) * gapCost
            trace[i * (m + 1)] = 1
            for j in stride(from: 1, through: m, by: 1) {
                let slot = ia[i - 1] * ub + ib[j - 1]
                var sub = costs[slot]
                if sub.isNaN {
                    sub = substitutionCost(wordsA[ia[i - 1]], wordsB[ib[j - 1]])
                    costs[slot] = sub
                }
                let diag = prev[j - 1] + sub
                let up = prev[j] + gapCost
                let left = cur[j - 1] + gapCost
                if diag <= up, diag <= left {
                    cur[j] = diag; trace[i * (m + 1) + j] = 0
                } else if up <= left {
                    cur[j] = up; trace[i * (m + 1) + j] = 1
                } else {
                    cur[j] = left; trace[i * (m + 1) + j] = 2
                }
            }
            swap(&prev, &cur)
        }
        var pairs: [Pair] = []
        var i = n, j = m
        if freeEndsInB, n > 0 {
            // `prev` holds the last row; end at its minimum (first on ties).
            for k in 0...m where prev[k] < prev[j] || (prev[k] == prev[j] && k < j) { j = k }
        }
        while i > 0 || (j > 0 && !freeEndsInB) {
            let t: UInt8 = i == 0 ? 2 : (j == 0 ? 1 : trace[i * (m + 1) + j])
            switch t {
            case 0: pairs.append(.both(i - 1, j - 1)); i -= 1; j -= 1
            case 1: pairs.append(.onlyA(i - 1)); i -= 1
            default: pairs.append(.onlyB(j - 1)); j -= 1
            }
        }
        return pairs.reversed()
    }
}
