import Foundation
import Testing
@testable import EditDayCore

struct SoundEffectTests {
    private func effect(at time: Double, lands: Double = 0.4, trimIn: Double? = nil) -> ProjectAudioTrack {
        var t = ProjectAudioTrack(id: UUID(), name: "whoosh", asset: "assets/audio/sfx-\(time).mp3", referenceSource: nil, offset: time - lands)
        t.sourceDuration = 1
        t.trimIn = trimIn
        t.effect = SoundEffect(kind: "whoosh", lands: lands)
        return t
    }

    private func project(_ tracks: [ProjectAudioTrack]) -> Project {
        var p = Project(id: "p", title: "p")
        p.sources = [Source(id: "a", mediaId: "a", path: "a.mov", role: .talent, duration: 60)]
        p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 10), Cut(id: "c2", source: "a", in: 10, out: 20)]
        var mix = ProjectAudio()
        mix.tracks = tracks
        p.audioMix = mix
        return p
    }

    private func landings(_ p: Project) -> [Double] { p.audioMix?.tracks.map { (($0.offset + ($0.effect?.lands ?? 0)) * 1000).rounded() / 1000 } ?? [] }

    private func cut(_ p: Project, _ range: ClosedRange<Double>) -> Project {
        var q = p
        q.cuts = CutEditor.removeOutputRange(range, cuts: p.cuts)
        PrecisionPicture.rippleTranscript(&q, from: p)
        return q
    }

    @Test func oldTracksHaveNoEffectAndANewOneIsKept() throws {
        var track = effect(at: 3)
        track.effect = nil
        let old = try JSONEncoder().encode(track)
        #expect(!String(decoding: old, as: UTF8.self).contains("effect"))
        #expect(try JSONDecoder().decode(ProjectAudioTrack.self, from: old) == track)
        track.effect = SoundEffect(kind: "made later", lands: 0.2)
        #expect(try JSONDecoder().decode(ProjectAudioTrack.self, from: JSONEncoder().encode(track)) == track)
        #expect(track.copy(id: UUID()).effect == track.effect, "a pasted effect is still one")
    }

    @Test func anEffectStaysOnItsMoment() {
        // It begins at 9.6, before the join at 10, and lands on it. Cutting right before the join must not make it late.
        #expect(landings(cut(project([effect(at: 10)]), 9...10)) == [9])
        #expect(landings(cut(project([effect(at: 10)]), 2...4)) == [8])
        #expect(landings(cut(project([effect(at: 10)]), 12...14)) == [10])
    }

    @Test func musicThatEndedBeforeDoesNotHoldAnEffectBack() {
        var music = ProjectAudioTrack(id: UUID(), name: "music", asset: "m.wav", referenceSource: nil, offset: 0)
        music.sourceDuration = 9
        #expect(landings(cut(project([music, effect(at: 10)]), 2...4)) == [0, 8])
    }

    @Test func effectsShareARowUnlessTheyOverlap() {
        let map = TimelineMap(cuts: project([]).cuts), a = effect(at: 2), b = effect(at: 6), c = effect(at: 6.2)
        #expect(AudioLanes.rows([a, b], map: map) == [[a.id, b.id]])
        #expect(AudioLanes.rows([a, b, c], map: map) == [[a.id, b.id], [c.id]])
    }

    @Test func theBestSoundIsNamedAfterItsKindAndShort() {
        let found = [("Fireball Passby", 2.0), ("Whoosh Loop", 0.6), ("Funky Whoosh", 39.6), ("Woosh Slide In", 0.57)]
        #expect(SoundEffectKind.whoosh.ranked(found, title: \.0, seconds: \.1).map(\.0).first == "Woosh Slide In")
        #expect(SoundEffectKind(named: " Swoosh ") == .whoosh && SoundEffectKind(named: "paper") == nil)
    }

    @Test func cuesComeFromWhatIsDrawnAndKeepApart() throws {
        var p = project([])
        p.cuts[1].transition = ClipTransition(.whip, seconds: 0.4)
        p.cuts[0].zoomKeyframes = [ZoomKeyframe(sourceTime: 1, scale: 1), ZoomKeyframe(sourceTime: 1.6, scale: 1.4),
                                   ZoomKeyframe(sourceTime: 7, scale: 1.4), ZoomKeyframe(sourceTime: 7.5, scale: 1)]
        func overlay(_ id: String, _ kind: CutawayKind, _ params: JSONValue? = nil) -> Cutaway {
            Cutaway(id: id, start: .t(0), end: .t(1), kind: kind, asset: "assets/\(id).png", params: params)
        }
        p.cutaways = [overlay("photo", .photo), overlay("card", .motion, ["template": "text-card", "values": ["text": "Hi"]]), overlay("near", .photo), overlay("gone", .photo)]
        var timeline = TimelineBuilder.build(project: p, words: nil, captions: nil, style: .default)
        func drawn(_ id: String, _ kind: String, _ start: Double) -> RenderTimeline.Cutaway {
            .init(id: id, kind: kind, asset: "assets/\(id).png", outputStart: start, outputEnd: start + 2)
        }
        timeline.cutaways = [drawn("photo", "photo", 3), drawn("card", "motion", 5), drawn("near", "photo", 10.3)]
        let cues = SoundEffectCues.find(in: p, timeline: timeline, map: TimelineMap(cuts: p.cuts))
        // The zoom back is no movement to hear, and the photo right after the transition is one sound too many.
        #expect(cues.map(\.kind) == [.whoosh, .shutter, .click, .whoosh])
        #expect(cues.map { ($0.time * 10).rounded() / 10 } == [1.3, 3, 5, 10])
        // A page's file name counts by whole words.
        for (page, kind) in [("prototype", SoundEffectKind.pop), ("research", .pop), ("search-bar", .typing), ("typewriter", .typing)] {
            var q = p
            q.cutaways[1].params = ["html": .string("motion/\(page).html")]
            #expect(SoundEffectCues.find(in: q, timeline: timeline, map: TimelineMap(cuts: q.cuts)).map(\.kind) == [.whoosh, .shutter, kind, .whoosh], "\(page)")
        }
        // What has a sound already is not suggested again.
        p.audioMix = ProjectAudio()
        p.audioMix?.tracks = [effect(at: 5)]
        #expect(SoundEffectCues.find(in: p, timeline: timeline, map: TimelineMap(cuts: p.cuts)).map(\.kind) == [.whoosh, .shutter, .whoosh])
    }
}
