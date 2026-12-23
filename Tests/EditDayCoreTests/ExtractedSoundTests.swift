import Foundation
import Testing
@testable import EditDayCore

/// Cutting words in a clip whose voice was extracted used to leave the words in the voice, and shift the rest of it.
struct ExtractedSoundTests {
    /// Seconds of a 30 s recording that are on the timeline; the sound of 10–20 was extracted.
    private func cuts(_ kept: [Bool]) -> [Cut] {
        var cuts: [Cut] = []
        for (second, on) in kept.enumerated() where on {
            let boundary = second == 10 || second == 20
            if let last = cuts.last, last.out == Double(second), !boundary { cuts[cuts.count - 1].out += 1 } else {
                cuts.append(Cut(id: "c\(second)", source: "a", in: Double(second), out: Double(second + 1)))
            }
        }
        return cuts
    }
    private func project() -> Project {
        var p = Project(id: "p", title: "p")
        p.sources = [Source(id: "a", mediaId: "a", path: "a.mov", role: .talent, duration: 30)]
        p.cuts = cuts([Bool](repeating: true, count: 30))
        var track = ProjectAudioTrack(id: UUID(), name: "a sound", asset: "sound.wav", referenceSource: nil, offset: 10)
        track.sourceDuration = 10
        track.fades = ClipFades(fadeIn: 0.2, fadeOut: 0.3)
        track.origin = SoundOrigin(source: "a", start: 10)
        var mix = ProjectAudio()
        mix.tracks = [track]
        p.audioMix = mix
        return p
    }
    private func change(_ p: inout Project, to kept: [Bool]) {
        let before = p
        p.cuts = cuts(kept)
        PrecisionPicture.rippleTranscript(&p, from: before)
    }
    private func heard(_ p: Project) -> [[Double]] {
        (p.audioMix?.tracks ?? []).map { [$0.offset + ($0.trimIn ?? 0), $0.offset + ($0.trimOut ?? $0.sourceDuration ?? 0)] }
    }

    @Test func aCutTakesTheWordsOutOfTheSoundAndRestoringJoinsIt() throws {
        let start = project()
        var p = start, kept = [Bool](repeating: true, count: 30)
        for second in 13...14 { kept[second] = false }
        change(&p, to: kept)
        #expect(heard(p) == [[10, 13], [13, 18]])
        let tracks = try #require(p.audioMix?.tracks)
        #expect(tracks[1].trimIn == 5 && tracks[0].id == start.audioMix?.tracks[0].id && tracks[0].id != tracks[1].id)
        #expect(tracks[0].fades == ClipFades(fadeIn: 0.2, fadeOut: 0) && tracks[1].fades == ClipFades(fadeIn: 0, fadeOut: 0.3))
        kept = kept.map { _ in true }
        change(&p, to: kept)
        #expect(p.audioMix == start.audioMix)
    }

    @Test func soundMovedOffItsClipIsFree() {
        var p = project(), kept = [Bool](repeating: true, count: 30)
        p.audioMix?.tracks[0].offset = 4
        for second in 13...14 { kept[second] = false }
        change(&p, to: kept)
        #expect(heard(p) == [[4, 14]])
    }

    @Test func aSoundTheUserSplitStaysSplit() throws {
        var p = project(), kept = [Bool](repeating: true, count: 30)
        let track = try #require(p.audioMix?.tracks.first)
        let halves = try AudioTrackEditing.split(track, frame: 15 * 30, duration: 10, grid: FrameGrid(fps: 30))
        p.audioMix?.tracks = [halves.0, halves.1]
        kept[17] = false
        change(&p, to: kept)
        #expect(heard(p) == [[10, 15], [15, 17], [17, 19]])
    }

    @Test func everyKeptSecondPlaysItsOwnSoundOnceAfterAnyEdits() {
        for seed in 1...400 as ClosedRange<UInt64> {
            var random = SplitMix(state: seed), p = project(), kept = [Bool](repeating: true, count: 30)
            for step in 0..<8 {
                let from = Int.random(in: 0..<30, using: &random), to = min(29, from + Int.random(in: 0...6, using: &random))
                let value = step > 0 && Bool.random(using: &random)
                var next = kept
                for second in from...to { next[second] = value }
                // Once every word of the clip is gone its sound is gone too.
                guard next[10..<20].contains(true), next != kept else { continue }
                change(&p, to: next)
                kept = next
                let map = TimelineMap(cuts: p.cuts), tracks = p.audioMix?.tracks ?? []
                #expect(Set(tracks.map(\.id)).count == tracks.count, "seed \(seed) step \(step)")
                for second in 10..<20 where kept[second] {
                    guard let entry = map.entries.first(where: { $0.sourceIn <= Double(second) && $0.sourceOut > Double(second) }) else { continue }
                    let time = entry.output(atSource: Double(second) + 0.5)
                    let playing = tracks.filter { $0.offset + ($0.trimIn ?? 0) < time && $0.offset + ($0.trimOut ?? 10) > time }
                    #expect(playing.count == 1 && abs(time - (playing.first?.offset ?? 0) + 10 - Double(second) - 0.5) < 1e-6, "seed \(seed) step \(step) second \(second)")
                }
                let length = tracks.map { ($0.trimOut ?? 10) - ($0.trimIn ?? 0) }.reduce(0, +)
                #expect(abs(length - Double(kept[10..<20].filter { $0 }.count)) < 1e-6, "seed \(seed) step \(step)")
            }
        }
    }

    /// Restoring words over the edge of the clip used to stretch the muted clip, so the words past the edge came back silent.
    @Test func wordsRestoredPastTheClipsEdgeAreHeardAgain() throws {
        for (removed, muted) in [(19.0...22.0, 1), (8.0...12.0, 1)] {
            var p = project()
            p.cuts[muted].includeAudio = false
            let start = p
            var cut = p
            cut.cuts = CutEditor.removeOutputRange(removed, cuts: p.cuts)
            PrecisionPicture.rippleTranscript(&cut, from: p)
            p = cut
            p.cuts = CutEditor.insert(removed, into: cut.cuts, sourceId: "a")
            PrecisionPicture.rippleTranscript(&p, from: cut)
            #expect(p.cuts == start.cuts, "\(p.cuts.map { ($0.in, $0.out, $0.includeAudio) })")
            #expect(heard(p) == [[10, 20]])
        }
    }

    /// Clips of one recording in another order still have one place each.
    @Test func soundFollowsWordCutsWhenClipsWereReordered() {
        var p = project()
        p.cuts = [Cut(id: "c1", source: "a", in: 20, out: 30), Cut(id: "c2", source: "a", in: 10, out: 20)]
        let before = p
        p.cuts = CutEditor.removeOutputRange(14...16, cuts: p.cuts)
        PrecisionPicture.rippleTranscript(&p, from: before)
        #expect(heard(p) == [[10, 14], [14, 18]])
    }

    @Test func oldTracksReadAndWriteWithoutAnOrigin() throws {
        let old = Data(#"{"id":"1E568194-6699-4E6E-924B-B3BB7A0722B7","name":"n","asset":"a.wav","offset":1,"level":{"gainDB":0,"muted":false}}"#.utf8)
        let track = try JSONDecoder().decode(ProjectAudioTrack.self, from: old)
        #expect(track.origin == nil)
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(track)) as? [String: Any])
        #expect(json["origin"] == nil)
        var marked = track
        marked.origin = SoundOrigin(source: "a", start: 2)
        #expect(try JSONDecoder().decode(ProjectAudioTrack.self, from: JSONEncoder().encode(marked)) == marked)
    }
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
