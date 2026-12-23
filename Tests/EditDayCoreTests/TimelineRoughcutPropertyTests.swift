import Foundation
import Testing
@testable import EditDayCore

/// Random timelines: speeds, gaps, repeated footage, clips without speech, words off by a little.
@Suite struct TimelineRoughcutPropertyTests {
    struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ (state >> 29)
        }
    }

    @Test(arguments: 0..<60) func keepsEveryWordAndEverythingInPlace(seed: UInt64) {
        var r = Random(state: seed &* 7919 &+ 17)
        for _ in 0..<10 {
            var p = Project(id: "p", title: "p"), silences: [String: [ClosedRange<Double>]] = [:], words: [Word] = []
            p.sources = ["a", "b", "shot"].map { Source(id: $0, mediaId: "sha256:\($0)", path: "media/\($0).mp4", role: .talent, duration: 30) }
            let positioned = Bool.random(using: &r)
            var at = 0.0
            for i in 0..<Int.random(in: 1...6, using: &r) {
                let start = Double.random(in: 0...20, using: &r)
                var cut = Cut(id: "c\(i)", source: ["a", "b", "shot"].randomElement(using: &r) ?? "a", in: start, out: start + .random(in: 0.5...10, using: &r))
                if Bool.random(using: &r) { cut.speed = [0.5, 1.5, 2].randomElement(using: &r) }
                if positioned { at += .random(in: 0...2, using: &r); cut.outputStart = at; at += (cut.out - cut.in) / cut.effectiveSpeed }
                p.cuts.append(cut)
            }
            let vocabulary = ["the", "phone", "sends", "a", "coil", "it", "works", "again", "and."]
            for id in ["a", "b"] {
                var t = Double.random(in: 0...2, using: &r), quiet: [ClosedRange<Double>] = [], last = 0.0
                while t < 29 {
                    if t - last >= 0.3 { quiet.append(last...t) }
                    let shift = Double.random(in: -0.1...0.1, using: &r)
                    words.append(Word(text: vocabulary.randomElement(using: &r) ?? "a", start: max(0, t + shift), end: t + 0.3 + shift, source: id))
                    last = t + 0.3
                    t += Int.random(in: 0..<6, using: &r) == 0 ? .random(in: 0.5...4, using: &r) : 0.35
                }
                silences[id] = quiet
            }
            let transcript = WordTranscript(engine: "t", words: words), before = p, map = TimelineMap(cuts: p.cuts)
            let plan = TimelineRoughcut.plan(words: transcript, cuts: p.cuts, silences: silences)
            TimelineRoughcut.apply(plan.removed, to: &p)
            let after = TimelineMap(cuts: p.cuts)

            let dropped = Set(plan.retakes.flatMap { Array($0.droppedWords) })
            for (i, word) in plan.words.enumerated() where !dropped.contains(i) {
                let hit = plan.removed.contains { $0.start < word.end - 1e-6 && $0.end > word.start + 1e-6 }
                #expect(!hit, "seed \(seed): \(word) was cut")
            }
            let removed = plan.removed.reduce(0) { $0 + $1.duration }
            #expect(abs(map.duration - removed - after.duration) < 0.05, "seed \(seed): \(map.duration) − \(removed) ≠ \(after.duration)")
            #expect(before.cuts.filter { $0.source == "shot" }.map(\.out) == p.cuts.filter { $0.source == "shot" }.map(\.out))
            #expect(before.cuts.filter { $0.source == "shot" }.map(\.in) == p.cuts.filter { $0.source == "shot" }.map(\.in))
            #expect(Set(p.cuts.map(\.id)).count == p.cuts.count)
            #expect(zip(after.entries, after.entries.dropFirst()).allSatisfy { $0.outputEnd <= $1.outputStart + 1e-6 })
            #expect(p.cuts.allSatisfy { $0.out > $0.in })
        }
    }
}
