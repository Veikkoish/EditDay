import Foundation
import Testing
@testable import EditDayCore

/// Voice-overs, extracted sound and later music used to stay where they were when footage before them was cut.
struct AudioRippleTests {
    private func project(_ tracks: [(name: String, offset: Double, length: Double, trimIn: Double?)]) -> Project {
        var p = Project(id: "p", title: "p")
        p.sources = [Source(id: "a", mediaId: "a", path: "a.mov", role: .talent, duration: 60)]
        p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 10), Cut(id: "c2", source: "a", in: 10, out: 20), Cut(id: "c3", source: "a", in: 20, out: 30)]
        var mix = ProjectAudio()
        mix.tracks = tracks.map {
            var t = ProjectAudioTrack(id: UUID(), name: $0.name, asset: "\($0.name).wav", referenceSource: nil, offset: $0.offset)
            t.sourceDuration = $0.length; t.trimIn = $0.trimIn
            return t
        }
        p.audioMix = mix
        return p
    }
    private func offsets(_ p: Project) -> [Double] { (p.audioMix?.tracks ?? []).map { ($0.offset * 1000).rounded() / 1000 } }
    private func cut(_ p: Project, _ range: ClosedRange<Double>) -> Project {
        var q = p
        q.cuts = CutEditor.removeOutputRange(range, cuts: p.cuts)
        PrecisionPicture.rippleTranscript(&q, from: p)
        return q
    }

    @Test func soundAfterACutMovesWithItsFootageAndMusicRunsOn() {
        let p = project([("music", 0, 30, nil), ("voice", 10, 5, nil), ("before", 1, 2, nil), ("inside", 5.5, 1, nil)])
        #expect(offsets(cut(p, 5...6)) == [0, 9, 1, 5])
    }

    @Test func restoringTheWordsPutsEverythingBack() {
        for range in [5.0...6.0, 0.0...2.0] {
            let p = project([("music", 0, 12, nil), ("next song", 12, 18, nil), ("voice", 20, 5, nil)])
            let shorter = cut(p, range)
            var back = shorter
            back.cuts = p.cuts
            PrecisionPicture.rippleTranscript(&back, from: shorter)
            #expect(offsets(shorter) == [0, 12, 20 - (range.upperBound - range.lowerBound)], "songs in a row stay in a row")
            #expect(offsets(back) == offsets(p))
        }
    }

    @Test func aTrimmedTrackMovesByWhatIsHeard() {
        // Heard from 6 on, although the recording itself would start at 2.
        #expect(offsets(cut(project([("voice", 2, 10, 4)]), 3...4)) == [1])
        // Heard from 6 on, before the cut.
        #expect(offsets(cut(project([("voice", 2, 10, 4)]), 8...9)) == [2])
    }

    @Test func deletingAndInsertingClipsMoveItOnce() throws {
        var deleted = project([("music", 0, 30, nil), ("voice", 20, 5, nil)])
        #expect(try PrecisionPicture.apply(.delete(.picture("c1")), project: &deleted))
        #expect(offsets(deleted) == [0, 10])
        var inserted = project([("music", 0, 30, nil), ("voice", 10, 5, nil), ("trimmed", 8, 9, 4)])
        try PrecisionPicture.insert(Source(id: "b", mediaId: "b", path: "b.mov", role: .broll, duration: 3), into: &inserted, at: 10)
        #expect(offsets(inserted) == [0, 13, 11])
    }

    @Test func aFasterClipPullsLaterSoundWithIt() {
        var p = project([("music", 0, 30, nil), ("in it", 4, 2, nil), ("voice", 10, 5, nil)])
        #expect(ClipSpeedEditing.setSpeed(2, ids: ["c1"], project: &p) == 1)
        #expect(offsets(p) == [0, 2, 5])
    }

    @Test func linkedRecordingsAreLeftAlone() {
        var p = project([("mic", 12, 30, nil)])
        p.audioMix?.tracks[0].referenceSource = "a"
        #expect(offsets(cut(p, 5...6)) == [12])
    }

    /// Words follow the first place their footage plays, so cutting them changes only the hook.
    @Test func aWordCutInFootageThatPlaysTwiceMovesWhatComesAfter() {
        var p = project([("voice", 20, 5, nil)])
        p.cuts = [Cut(id: "hook", source: "a", in: 55, out: 60), Cut(id: "body", source: "a", in: 0, out: 60)]
        p.captions.manual = [RenderTimeline.Caption(text: "On the body", start: 20, end: 21)]
        var q = p
        q.cuts = [Cut(id: "hook", source: "a", in: 55, out: 57), Cut(id: "c3", source: "a", in: 58, out: 60), p.cuts[1]]
        PrecisionPicture.rippleTranscript(&q, from: p)
        #expect(q.captions.manual.first?.start == 19 && offsets(q) == [19])
        // The whole hook.
        q = p
        q.cuts = [p.cuts[1]]
        PrecisionPicture.rippleTranscript(&q, from: p)
        #expect(q.captions.manual.first?.start == 15 && offsets(q) == [15])
    }
}
