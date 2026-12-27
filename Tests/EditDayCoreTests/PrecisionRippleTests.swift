import Foundation
import Testing
@testable import EditDayCore

/// Deleting and trimming on V1 with everything later pulled along.
struct PrecisionRippleTests {
    /// Three 3 s clips; a graphic at 7–8, a voice-over at 7, music from 0 to 5, a manual caption at 6–7, a section at 6–9.
    private func project() throws -> Project {
        var p = Project(id: "p", title: "t", sources: [Source(id: "a", mediaId: "a", path: "a.mov", duration: 30)],
                        compositionSections: [CompositionSection(startMs: 6000, endMs: 9000, mode: .hidden)])
        p.cuts = [Cut(id: "x", source: "a", in: 2, out: 5), Cut(id: "y", source: "a", in: 10, out: 13), Cut(id: "z", source: "a", in: 20, out: 23)]
        var graphic = Cutaway(id: "g", start: .t(21), end: .t(22), kind: .photo, asset: "g.png")
        graphic.manualRange = 7...8
        p.cutaways = [graphic]
        var mix = ProjectAudio()
        mix.tracks = [track("music", at: 0, length: 5), track("voice", at: 7, length: 1)]
        p.audioMix = mix
        p.captions.manual = [try JSONDecoder().decode(RenderTimeline.Caption.self,
            from: Data(#"{"text":"mine","start":6,"end":7,"identity":"m","origin":"m","manual":true}"#.utf8))]
        return p
    }

    private func track(_ name: String, at offset: Double, length: Double) -> ProjectAudioTrack {
        var track = ProjectAudioTrack(id: UUID(), name: name, asset: "\(name).wav", referenceSource: nil, offset: offset)
        track.sourceDuration = length
        return track
    }

    private func apply(_ edit: PrecisionEdit, to p: inout Project, _ ripple: PrecisionRipple) throws {
        let timeline = TimelineBuilder.build(project: p, words: nil, captions: nil, style: CaptionStyle())
        if try !PrecisionGroup.apply(edit, project: &p, timeline: timeline, ripple: ripple) {
            #expect(try PrecisionPicture.apply(edit, project: &p, timeline: timeline, ripple: ripple))
        }
    }

    private func expectShifted(_ p: Project, by d: Double, _ location: SourceLocation = #_sourceLocation) {
        func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-6 } ?? false }
        #expect(near(p.cutaways.first?.manualRange?.lowerBound, 7 + d), sourceLocation: location)
        #expect(near(p.audioMix?.tracks.first { $0.name == "voice" }?.offset, 7 + d), sourceLocation: location)
        #expect(near(p.audioMix?.tracks.first { $0.name == "music" }?.offset, 0), sourceLocation: location)
        #expect(near(p.captions.manual.first?.start, 6 + d), sourceLocation: location)
        #expect(p.compositionSections?.first?.startMs == Int(((6 + d) * 1000).rounded()), sourceLocation: location)
        let last = TimelineMap(cuts: p.cuts).entries.last
        #expect(near(last?.outputStart, 6 + d) && last?.sourceIn == 20, sourceLocation: location)
    }

    @Test(arguments: [false, true]) func everyTrimMovesAllLaterItemsAlike(placed: Bool) throws {
        // Middle clip 3–6: its end and its start, shorter and longer, past the neighbours.
        for (edge, second, shift) in [(PrecisionEdge.end, 5.0, -1.0), (.end, 8, 2), (.start, 4, -1), (.start, 1, 2)] {
            var p = try project()
            if placed { for i in p.cuts.indices { p.cuts[i].outputStart = Double(i) * 3 } }
            try apply(.trim(.picture("y"), edge, Int(second * p.format.fps)), to: &p, .everything)
            expectShifted(p, by: shift)
            #expect(TimelineMap(cuts: p.cuts).entries[1].outputStart == 3)
        }
    }

    @Test func theFirstClipCanGrowAtItsStart() throws {
        var p = try project()
        try apply(.trim(.picture("x"), .start, Int(-1 * p.format.fps)), to: &p, .everything)
        #expect(p.cuts[0].in == 1)
        expectShifted(p, by: 1)
        #expect(throws: (any Error).self) {
            try apply(.trim(.picture("x"), .start, 0), to: &p, .everything)
        }
    }

    @Test func deletingMovesAllLaterItemsAlike() throws {
        for edit in [PrecisionEdit.delete(.picture("y")), .deleteMany([.picture("y")])] {
            var p = try project()
            try apply(edit, to: &p, .everything)
            expectShifted(p, by: -3)
            // Without the setting the voice-over is held back by the music before it.
            p = try project()
            try apply(edit, to: &p, .standard)
            #expect(p.audioMix?.tracks.last?.offset == 5)
        }
    }

    /// Sound taken out of the trimmed clip is trimmed with it, so it stays in step with the picture.
    @Test func extractedSoundStaysInStep() throws {
        var p = try project()
        var sound = track("own", at: 3, length: 3)
        sound.origin = SoundOrigin(source: "a", start: 10)
        p.audioMix?.tracks.append(sound)
        p.cuts[1].includeAudio = false
        try apply(.trim(.picture("y"), .start, Int(4 * p.format.fps)), to: &p, .everything)
        let after = try #require(p.audioMix?.tracks.first { $0.name == "own" })
        #expect(abs(after.offset - 2) < 1e-6 && abs((after.trimIn ?? 0) - 1) < 1e-6)
    }
}
