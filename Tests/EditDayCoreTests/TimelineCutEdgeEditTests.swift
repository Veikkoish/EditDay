import Foundation
import Testing
@testable import EditDayCore

@Suite struct TimelineCutEdgeEditTests {
    let words = (0..<12).map { Word(text: "w\($0)", start: Double($0), end: Double($0) + 0.6) }
    /// Roughcut-style padded cuts: words 0-3, 6-8 and 9-11 kept (a silence-only cut between 8 and 9), 4-5 removed.
    let cuts = [Cut(id: "c1", source: "s", in: 0, out: 3.72), Cut(id: "c2", source: "s", in: 5.92, out: 8.72),
                Cut(id: "c3", source: "s", in: 8.9, out: 11.72)]
    var kept: [Bool] { CutEditor.keptMask(words: words, cuts: cuts, sourceId: "s") }

    func propose(_ entry: Int, _ edge: CutEdgeDrag.Edge, _ d: Double) -> CutEdgeDrag.Change? {
        CutEdgeDrag.propose(entry: entry, edge: edge, delta: d, map: TimelineMap(cuts: cuts), words: words,
                            kept: kept, sourceId: "s")
    }

    func check(_ change: CutEdgeDrag.Change?, flips expected: Set<Int>) throws {
        let c = try #require(change)
        let next: [Cut] = switch c {
        case .remove(let r): CutEditor.removeWords(r, words: words, cuts: cuts, sourceId: "s")
        case .restore(let r): CutEditor.restoreWords(r, words: words, cuts: cuts, sourceId: "s")
        }
        let after = CutEditor.keptMask(words: words, cuts: next, sourceId: "s")
        #expect(Set(words.indices.filter { after[$0] != kept[$0] }) == expected)
    }

    @Test func trailingRestore() throws {
        #expect(propose(0, .trailing, 0.5) == nil)  // word 4's midpoint (4.3) not passed
        #expect(propose(0, .trailing, 0.7) == .restore(4...4))
        #expect(propose(0, .trailing, 10) == .restore(4...5))  // stops at the first kept word
        try check(propose(0, .trailing, 10), flips: [4, 5])
    }

    @Test func leadingRestore() throws {
        #expect(propose(1, .leading, -0.7) == .restore(5...5))
        #expect(propose(1, .leading, -10) == .restore(4...5))
        try check(propose(1, .leading, -0.7), flips: [5])
    }

    @Test func trailingRemove() throws {
        #expect(propose(0, .trailing, -1.5) == .remove(2...3))
        try check(propose(0, .trailing, -1.5), flips: [2, 3])
        #expect(propose(2, .trailing, -100) == .remove(9...11))
    }

    @Test func leadingRemove() throws {
        #expect(propose(1, .leading, 1.5) == .remove(6...7))
        try check(propose(1, .leading, 1.5), flips: [6, 7])
    }

    @Test func paddingCutsBetweenKeptWords() {
        #expect(propose(1, .trailing, 5) == nil)   // next word (9) is kept by the next entry
        #expect(propose(2, .leading, -5) == nil)
        #expect(propose(0, .leading, -5) == nil)
    }

    @Test func invalidInput() {
        #expect(propose(9, .trailing, 1) == nil)
        #expect(propose(0, .trailing, 0) == nil)
        #expect(CutEdgeDrag.propose(entry: 0, edge: .trailing, delta: 1, map: TimelineMap(cuts: cuts), words: words,
                                    kept: kept, sourceId: "other") == nil)
    }
}
