import Foundation
import Testing
@testable import EditDayCore

@Suite struct TimelineRoughcutTests {
    /// Recordings a and b (10 s each) with a shot nobody speaks in between them.
    static func project() -> Project {
        var p = Project(id: "p", title: "p")
        p.sources = ["a", "b", "shot"].map { Source(id: $0, mediaId: "sha256:\($0)", path: "media/\($0).mp4", role: .talent, duration: 10) }
        var fast = Cut(id: "c3", source: "b", in: 0, out: 10)
        fast.speed = 2
        p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 10), Cut(id: "c2", source: "shot", in: 2, out: 5), fast]
        return p
    }

    static func words(_ list: [(String, String, Double)]) -> WordTranscript {
        WordTranscript(engine: "t", words: list.map { Word(text: $0.1, start: $0.2, end: $0.2 + 0.4, source: $0.0) })
    }

    static let speech = words([("a", "One.", 1), ("a", "Two.", 1.5), ("a", "Three.", 6), ("b", "Four.", 4), ("b", "Five.", 4.5)])
    static let silences = ["a": [0...1, 1.9...6, 6.4...10], "b": [0...4, 4.9...10]] as [String: [ClosedRange<Double>]]

    @Test func cutsPausesInEveryRecordingAndLeavesOtherShotsWhole() {
        var p = Self.project()
        let plan = TimelineRoughcut.plan(words: Self.speech, cuts: p.cuts, silences: Self.silences)
        TimelineRoughcut.apply(plan.removed, to: &p)
        let shot = p.cuts.first { $0.source == "shot" }
        #expect(shot?.in == 2 && shot?.out == 5)
        for word in Self.speech.words {
            #expect(p.cuts.contains { $0.source == word.source && $0.in < word.start && $0.out > word.end }, "\(word.text) is whole")
        }
        let speech = p.cuts.filter { $0.source != "shot" }.reduce(0) { $0 + $1.out - $1.in }
        #expect(speech < 5, "20 s of footage with 2 s of words")
        #expect(p.cuts.filter { $0.source == "b" }.allSatisfy { $0.effectiveSpeed == 2 })
        #expect(Set(p.cuts.map(\.id)).count == p.cuts.count)
        // Running it again finds nothing more.
        #expect(TimelineRoughcut.plan(words: Self.speech, cuts: p.cuts, silences: Self.silences).removed.isEmpty)
    }

    @Test func aRetakeInTheNextRecordingIsFound() {
        var p = Self.project()
        p.cuts.remove(at: 1)
        let line = ["The", "phone", "sends", "the"], again = line + ["answer", "back."]
        var said: [(String, String, Double)] = [("a", "Hello.", 7)]
        for (i, word) in line.enumerated() { said.append(("a", word, 8 + Double(i) * 0.45)) }
        for (i, word) in again.enumerated() { said.append(("b", word, 1 + Double(i) * 0.45)) }
        let words = Self.words(said)
        let plan = TimelineRoughcut.plan(words: words, cuts: p.cuts, silences: [:])
        #expect(plan.retakes.count == 1)
        TimelineRoughcut.apply(plan.removed, to: &p)
        #expect(p.cuts.filter { $0.source == "a" }.allSatisfy { $0.out < 8 })
        #expect(p.cuts.contains { $0.source == "b" && $0.in <= 1 && $0.out > 3.6 })
    }

    @Test func overlaysAndGapsFollowTheirFootage() {
        var p = Self.project()
        p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 10), Cut(id: "c2", source: "shot", in: 2, out: 5)]
        p.cuts[0].outputStart = 0
        p.cuts[1].outputStart = 12
        p.captions.manual = [RenderTimeline.Caption(text: "On the shot", start: 13, end: 14)]
        let plan = TimelineRoughcut.plan(words: Self.speech, cuts: p.cuts, silences: Self.silences)
        TimelineRoughcut.apply(plan.removed, to: &p)
        let map = TimelineMap(cuts: p.cuts)
        #expect(map.entries.count == 3)
        #expect(abs(map.entries[2].outputStart - map.entries[1].outputEnd - 2) < 1e-6, "the gap before the shot stays 2 s")
        #expect(abs((p.captions.manual.first?.start ?? 0) - map.entries[2].outputStart - 1) < 1e-6)
    }

    @Test func nothingIsCutWithoutWordsOnTheTimeline() {
        let p = Self.project()
        let plan = TimelineRoughcut.plan(words: Self.words([("gone", "Hi", 1)]), cuts: p.cuts, silences: Self.silences)
        #expect(plan.removed.isEmpty)
    }

    /// A voice-over: words are tied to the picture under them, but cutting that picture leaves the voice whole.
    @Test func picturesUnderAVoiceOverAreLeftAlone() {
        var p = Self.project()
        p.cuts = [Cut(id: "c1", source: "shot", in: 0, out: 10), Cut(id: "c2", source: "a", in: 0, out: 10)]
        let speech = Self.words([("shot", "Over", 1), ("shot", "it.", 1.5), ("shot", "Then", 8), ("a", "One.", 1), ("a", "Two.", 6)])
        let voice = ProjectAudioTrack(id: UUID(), name: "voice", asset: "v.wav", referenceSource: nil, offset: 0)
        p.audioMix = ProjectAudio()
        p.audioMix?.tracks = [voice]
        p.audioMix?.tracks[0].sourceDuration = 10
        let talking: [ClosedRange<Double>] = [0...1, 1.4...6, 6.4...10]
        // The shot is silent under the voice, or its sound was never measured.
        for shot in [[0...10], []] as [[ClosedRange<Double>]] {
            let plan = TimelineRoughcut.plan(words: speech, project: p, silences: ["shot": shot, "a": talking])
            #expect(!plan.removed.isEmpty)
            #expect(plan.removed.allSatisfy { $0.start >= 10 }, "\(shot): \(plan.removed)")
        }
        // A microphone linked to the recording is that recording's voice, however quiet the camera was.
        p.audioMix?.tracks[0].referenceSource = "shot"
        #expect(TimelineRoughcut.plan(words: speech, project: p, silences: ["shot": [0...10], "a": talking]).removed.contains { $0.start < 7 })
    }

    /// The ending played first as a hook: its words are tied to the hook, and used to be cut from the ending as a pause.
    @Test func footageUsedAgainKeepsItsWordsInBothPlaces() {
        var p = Self.project()
        p.sources[0].duration = 60
        p.cuts = [Cut(id: "hook", source: "a", in: 55, out: 60), Cut(id: "body", source: "a", in: 0, out: 60)]
        let words = WordTranscript(engine: "t", source: "a", words: stride(from: 0, to: 59.9, by: 0.4).map {
            Word(text: "w\(Int(($0 * 10).rounded()))", start: $0, end: $0 + 0.4)
        })
        for silences in [["a": []], [:]] as [[String: [ClosedRange<Double>]]] {
            let plan = TimelineRoughcut.plan(words: words, cuts: p.cuts, silences: silences)
            #expect(plan.removed.allSatisfy { $0.end <= 60.2 }, "\(plan.removed)")
        }
    }
}
