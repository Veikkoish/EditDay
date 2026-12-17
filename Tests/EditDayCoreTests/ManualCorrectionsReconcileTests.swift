import Foundation
import Testing
@testable import EditDayCore

@Suite struct ManualCorrectionsReconcileTests {
    let t = WordTranscript(engine: "fake", source: "a", words: [
        Word(text: "hello", start: 0.5, end: 0.9), Word(text: "there", start: 1.0, end: 1.4),
        Word(text: "friend", start: 1.5, end: 2.0), Word(text: "now", start: 2.1, end: 2.4),
    ])

    func timings(_ t: WordTranscript) -> [[UInt64]] {
        t.words.map { [$0.start.bitPattern, $0.end.bitPattern] }
    }

    @Test func upsertAddsAnchoredCorrectionAndKeepsTheFirstOriginal() {
        var c = ManualCorrections.upsert([], word: 1, text: "their", in: t)
        #expect(c == [Transcript.Correction(word: 1, text: "their", original: "there", start: 1.0)])
        var shown = t
        shown.words[1].text = "their"
        c = ManualCorrections.upsert(c, word: 1, text: "they're", in: shown)
        #expect(c.count == 1 && c[0].text == "they're" && c[0].original == "there" && c[0].start == 1.0)
        shown.words[1].text = "they're"
        #expect(ManualCorrections.upsert(c, word: 1, text: "there", in: shown).isEmpty)  // back to the original
        #expect(ManualCorrections.upsert([], word: 2, text: "friend", in: t).isEmpty)    // unchanged
        #expect(ManualCorrections.upsert([], word: 9, text: "x", in: t).isEmpty)         // unknown word
    }

    @Test func reconcileAddsAndRemovesTextOnly() {
        let c = [Transcript.Correction(word: 1, text: "their", original: "there", start: 1.0)]
        let added = ManualCorrections.reconcile(t, applied: [], corrections: c)
        #expect(added.changed && added.transcript.words.map(\.text) == ["hello", "their", "friend", "now"])
        #expect(added.applied == [AppliedCorrection(word: 1, start: 1.0, original: "there", text: "their")])
        #expect(timings(added.transcript) == timings(t))
        let removed = ManualCorrections.reconcile(added.transcript, applied: added.applied, corrections: [])
        #expect(removed.changed && removed.transcript == t && removed.applied.isEmpty)
        let again = ManualCorrections.reconcile(added.transcript, applied: added.applied, corrections: c)
        #expect(!again.changed && again.transcript == added.transcript)
    }

    @Test func changedCorrectionRestoresThenReapplies() {
        let first = ManualCorrections.reconcile(t, applied: [], corrections: [
            Transcript.Correction(word: 1, text: "their", original: "there", start: 1.0)])
        let second = ManualCorrections.reconcile(first.transcript, applied: first.applied, corrections: [
            Transcript.Correction(word: 1, text: "they're", original: "there", start: 1.0)])
        #expect(second.transcript.words[1].text == "they're" && second.applied[0].original == "there")
    }

    @Test func aWordChangedByOthersIsNotReverted() {
        var edited = t
        edited.words[1].text = "THERE!"  // e.g. a new transcribe; the marker no longer describes this word
        let r = ManualCorrections.reconcile(edited, applied: [AppliedCorrection(word: 1, start: 1.0, original: "x", text: "their")],
                                            corrections: [])
        #expect(r.transcript == edited && r.applied.isEmpty && r.changed)
    }

    @Test func assumedAppliedMatchesWhatIsShown() {
        var shown = t
        shown.words[2].text = "pal"
        let c = [Transcript.Correction(word: 2, text: "pal", original: "friend", start: 1.5),
                 Transcript.Correction(word: 3, text: "later", original: "now", start: 2.1)]  // not baked in
        let applied = ManualCorrections.assumedApplied(shown, corrections: c)
        #expect(applied == [AppliedCorrection(word: 2, start: 1.5, original: "friend", text: "pal")])
        let r = ManualCorrections.reconcile(shown, applied: applied, corrections: [c[0]])
        #expect(!r.changed)
    }

    @Test func applyReportsTheAppliedList() {
        let r = ManualCorrections.apply([Transcript.Correction(word: 0, text: "hi", original: "hello", start: 0.5)],
                                        to: t, previousEngine: "fake")
        #expect(r.appliedList == [AppliedCorrection(word: 0, start: 0.5, original: "hello", text: "hi")])
    }

    @Test func cropIsParsedForPhotoAndVideoOnlyAndValidated() {
        var cut = RenderTimeline.Cutaway(id: "c", kind: "photo", asset: "a.jpg", outputStart: 0, outputEnd: 1,
                                         crop: NormalizedRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        #expect(cut.validCrop != nil && cut.invalidCropNote == nil)
        cut.crop = NormalizedRect(x: 0.6, y: 0, width: 0.5, height: 0.5)
        #expect(cut.validCrop == nil && cut.invalidCropNote != nil)
        cut.crop = NormalizedRect(x: 0, y: 0, width: 0.01, height: 0.5)
        #expect(cut.validCrop == nil)
        let json: JSONValue = .object(["x": .number(0.1), "y": .number(0.2), "w": .number(0.3), "h": .number(0.4)])
        #expect(TimelineBuilder.crop(json) == NormalizedRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4))
        #expect(TimelineBuilder.crop(.object(["x": .number(0.1)])) == nil)
    }
}
