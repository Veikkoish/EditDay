import EditDayCore
import Foundation
import Testing
@testable import EditDayEval

private func words(_ text: String, step: Double = 0.5, offset: Double = 0) -> [Word] {
    text.split(separator: " ").enumerated().map {
        Word(text: String($0.element), start: offset + Double($0.offset) * step, end: offset + Double($0.offset) * step + step * 0.8)
    }
}

@Test func cutAgreementIoU() {
    let r = CutAgreement.compute(ours: [0...10, 20...30], reference: [5...15, 20...30], duration: 40)
    #expect(abs(r.intersection - 15) < 1e-9)
    #expect(abs(r.iou - 15.0 / 25) < 1e-9)
    #expect(abs(r.precision - 0.75) < 1e-9 && abs(r.recall - 0.75) < 1e-9)
    let same = CutAgreement.compute(ours: [0...40], reference: [0...40], duration: 40)
    #expect(same.iou == 1)
    let clamped = CutAgreement.compute(ours: [-5...100], reference: [0...20], duration: 40)
    #expect(clamped.oursKept == 40 && abs(clamped.recall - 1) < 1e-9 && abs(clamped.precision - 0.5) < 1e-9)
}

@Test func referenceCutsDeriveOnSyntheticPair() {
    // Raw: 12 words, words 5-6 are a stray ("um uh"); the edit drops them and adds a new-take word at the end.
    let raw = words("one two three four five um uh six seven eight nine ten")
    let edit = words("one two three four five six seven eight nine ten brand new")
    let (kept, unmatched) = ReferenceCuts.derive(editWords: edit, rawWords: raw, minRun: 3, mergeGap: 0.3)
    // Runs: [one..five] and [six..ten] are 1.0 s apart in raw (um uh) -> stay separate.
    #expect(kept.count == 2)
    #expect(abs(kept[0].lowerBound - 0) < 1e-9 && abs(kept[0].upperBound - (4 * 0.5 + 0.4)) < 1e-9)
    #expect(abs(kept[1].lowerBound - 3.5) < 1e-9 && abs(kept[1].upperBound - (11 * 0.5 + 0.4)) < 1e-9)
    #expect(unmatched == 2)
    // A merge gap larger than the hole joins them.
    let merged = ReferenceCuts.derive(editWords: edit, rawWords: raw, minRun: 3, mergeGap: 1.5).kept
    #expect(merged.count == 1)
    // Short runs are ignored.
    let short = ReferenceCuts.derive(editWords: words("one two x one two y"), rawWords: words("one two q q one two"), minRun: 3)
    #expect(short.kept.isEmpty && short.unmatched == 6)
}

@Test func loudnessCheckRules() {
    let pass = LoudnessCheck.evaluate(inputLUFS: -22, outputLUFS: -14.3, outputTruePeak: -1.5)
    #expect(pass.pass)
    #expect(!LoudnessCheck.evaluate(inputLUFS: -22, outputLUFS: -12.5, outputTruePeak: -1.5).inRange)
    #expect(!LoudnessCheck.evaluate(inputLUFS: -22, outputLUFS: -14, outputTruePeak: -0.5).peakOK)
    let quieter = LoudnessCheck.evaluate(inputLUFS: -13.5, outputLUFS: -14.2, outputTruePeak: -2)
    #expect(quieter.inRange && quieter.peakOK && !quieter.notQuieter && !quieter.pass)
    // Input above target, level kept, limiter cost ≤ 0.5 LU: tolerated.
    #expect(LoudnessCheck.evaluate(inputLUFS: -13.5, outputLUFS: -13.9, outputTruePeak: -1.2).pass)
    // Input below target: only 0.1 LU slack.
    #expect(!LoudnessCheck.evaluate(inputLUFS: -14.5, outputLUFS: -14.8, outputTruePeak: -1.2).notQuieter)
    #expect(LoudnessCheck.evaluate(inputLUFS: -14.05, outputLUFS: -14.1, outputTruePeak: -1).pass)
}

/// `EDITDAY_WRITE_REF=1 swift test --filter writeSimCutsReference` regenerates refs/sim/cuts.ref.json.
@Test(.enabled(if: ProcessInfo.processInfo.environment["EDITDAY_WRITE_REF"] == "1"))
func writeSimCutsReference() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let editURL = root.appendingPathComponent("workspace/simedit/derived/words.whisper.json")
    let goldURL = root.appendingPathComponent("refs/sim/transcript.gold.json")
    let edit = try JSONDecoder().decode(WordTranscript.self, from: Data(contentsOf: editURL))
    let gold = try JSONDecoder().decode(WordTranscript.self, from: Data(contentsOf: goldURL))
    let (kept, unmatched) = ReferenceCuts.derive(editWords: edit.words, rawWords: gold.words)
    func r(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
    let total = kept.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
    let ref = CutsReference(
        source: "a", kept: kept.map { [r($0.lowerBound), r($0.upperBound)] }, unmatchedEditWords: unmatched,
        note: "Derived from whisper words of refs/sim/edit.mov aligned to transcript.gold.json: runs of >=3 matched words, "
            + "merged when <0.3 s apart. Kept \(String(format: "%.1f", total)) s of raw.")
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try enc.encode(ref).write(to: root.appendingPathComponent("refs/sim/cuts.ref.json"))
}
