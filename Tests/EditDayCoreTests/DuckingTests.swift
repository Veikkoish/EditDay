import Foundation
import Testing
@testable import EditDayCore

/// Who is heard speaking when, and what that does to the music.
@Suite struct DuckingTests {
    private static let words = [("one", 1.0), ("two", 1.6), ("three", 8.0)].map { Word(text: $0.0, start: $0.1, end: $0.1 + 0.4) }
    private let transcript = WordTranscript(engine: "t", source: "a", words: Self.words)

    private func project(_ change: (inout Project, inout ProjectAudio) -> Void = { _, _ in }) -> Project {
        var p = Project(id: "p", title: "p", sources: [Source(id: "a", mediaId: "a", path: "a.mov", duration: 20),
                                                      Source(id: "b", mediaId: "b", path: "b.mov", role: .broll, duration: 20)])
        p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 20)]
        var mix = ProjectAudio()
        mix.tracks = [track("Song", 60) { $0.duck = AudioDuck(by: 20) }]
        change(&p, &mix)
        p.audioMix = mix
        return p
    }

    private func track(_ name: String, _ length: Double, at offset: Double = 0, linked: String? = nil,
                       _ change: (inout ProjectAudioTrack) -> Void = { _ in }) -> ProjectAudioTrack {
        var track = ProjectAudioTrack(id: UUID(), name: name, asset: name + ".wav", referenceSource: linked, offset: offset)
        track.sourceDuration = length
        change(&track)
        return track
    }

    private func speech(_ p: Project, _ words: WordTranscript? = nil, none: Bool = false) throws -> HeardSpeech {
        try #require(TimelineBuilder.build(project: p, words: none ? nil : words ?? transcript, captions: [], style: .default).speech)
    }

    private func times(_ speech: HeardSpeech) -> [[Double]] {
        speech.spans.map { [$0.start, $0.end].map { ($0 * 1000).rounded() / 1000 } }
    }

    // MARK: - Who speaks

    @Test func wordsAreFoundWhereTheirFootagePlays() throws {
        #expect(times(try speech(project())) == [[1, 2], [8, 8.4]])
        // Cut, moved, twice as fast and played twice.
        let edited = project { p, _ in
            p.cuts = [Cut(id: "c1", source: "a", in: 7, out: 9), Cut(id: "c2", source: "a", in: 0, out: 4), Cut(id: "c3", source: "a", in: 7, out: 9)]
            p.cuts[1].speed = 2
        }
        #expect(times(try speech(edited)) == [[1, 1.4], [2.5, 3], [5, 5.4]])
        #expect(try speech(edited).note { $0 } == nil)
    }

    @Test func aProjectWithoutDuckingLooksForNothing() {
        let plain = project { _, mix in mix.tracks[0].duck = nil }
        #expect(TimelineBuilder.build(project: plain, words: transcript, captions: [], style: .default).speech == nil)
    }

    @Test func whatIsNotHeardDoesNotCount() throws {
        #expect(try speech(project { _, mix in mix.camera.muted = true }).spans.isEmpty)
        #expect(try speech(project { _, mix in mix.camera.gainDB = -60 }).spans.isEmpty)
        #expect(try speech(project { p, _ in p.cuts[0].includeAudio = false }).spans.isEmpty)
        #expect(try speech(project { p, _ in p.sources[0].hasAudio = false }).spans.isEmpty)
        #expect(try speech(project { _, mix in mix.camera.muted = true }).note { $0 } != nil)
        // Its picture is hidden, its sound plays on.
        #expect(try speech(project { p, _ in p.cuts[0].hidden = true }).spans.count == 2)
    }

    @Test func aMicrophoneSpeaksForTheMutedCamera() throws {
        func mic(_ change: @escaping (inout ProjectAudioTrack) -> Void) -> Project {
            project { _, mix in
                mix.camera.muted = true
                mix.tracks.append(track("Mic", 20, at: -1, linked: "a", change))
            }
        }
        #expect(times(try speech(mic { _ in })) == [[1, 2], [8, 8.4]])
        #expect(times(try speech(mic { $0.trimOut = 5 })) == [[1, 2]])
        #expect(try speech(mic { $0.level.muted = true }).spans.isEmpty)
        // Turned all the way down for the first words only (recording time is a second later).
        let quiet = [VolumeKeyframe(time: 5, gainDB: -60), VolumeKeyframe(time: 6, gainDB: 0)]
        #expect(times(try speech(mic { $0.volumeKeyframes = quiet })) == [[8, 8.4]])
    }

    @Test func extractedVoiceIsStillTheVoice() throws {
        func extracted(_ change: @escaping (inout ProjectAudioTrack) -> Void) -> Project {
            project { p, mix in
                p.cuts[0].includeAudio = false
                mix.tracks.append(track("a sound", 20) { $0.origin = SoundOrigin(source: "a", start: 0); change(&$0) })
            }
        }
        #expect(times(try speech(extracted { _ in })) == [[1, 2], [8, 8.4]])
        #expect(try speech(extracted { $0.level.muted = true }).spans.isEmpty)
        #expect(times(try speech(extracted { $0.offset = 3; $0.voice = true })) == [[4, 5], [11, 11.4]], "its words move with it")
        #expect(try speech(extracted { $0.voice = false }).spans.isEmpty)
        // The picture ends or runs faster, the voice goes on as it was.
        for change in [{ $0.out = 1.5 }, { $0.speed = 2 }] as [(inout Cut) -> Void] {
            var p = extracted { _ in }
            change(&p.cuts[0])
            #expect(times(try speech(p)) == [[1, 2], [8, 8.4]])
        }
        // Taken from footage nobody transcribed.
        let other = extracted { $0.origin = SoundOrigin(source: "b", start: 0) }
        #expect(try speech(other).unknown == ["b"] && speech(other).spans.isEmpty)
        #expect(times(try speech(other, none: true)) == [[0, 20]])
    }

    @Test func aVoiceOverCountsFromEndToEndAndVoicesNeverGoDown() throws {
        let p = project { _, mix in
            mix.camera.muted = true
            mix.tracks.append(track("Voice-over", 4, at: 10) { $0.trimIn = 1 })
            mix.tracks.append(track("narration.m4a", 2, at: 16) { $0.voice = true; $0.duck = AudioDuck() })
            mix.tracks.append(track("Voice-over", 5) { $0.voice = false })
            mix.tracks.append(track("jingle", 5))
        }
        #expect(times(try speech(p)) == [[11, 14], [16, 18]])
        #expect(p.audioMix?.tracks.map(\.ducks) == [true, false, false, false, false])
        #expect(track("Mic", 1, linked: "a") { $0.duck = AudioDuck() }.ducks == false)
        // Sound only, no picture at all.
        var alone = p
        (alone.cuts, alone.timelineCleared) = ([], true)
        #expect(times(try speech(alone)) == [[11, 14], [16, 18]])
    }

    @Test func withoutATranscriptAllOfTheClipCountsAndItIsSaid() throws {
        let p = project { p, _ in p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 4), Cut(id: "c2", source: "b", in: 0, out: 5)]; p.cuts[1].includeAudio = false }
        let found = try speech(p, none: true)
        #expect(times(found) == [[0, 4]] && found.guessed && found.note { $0 }?.contains("nothing is transcribed") == true)
    }

    @Test func aVoiceOverOverSilentFootageIsNoGuess() throws {
        let p = project { _, mix in mix.camera.muted = true; mix.tracks.append(track("Voice-over", 4, at: 10)) }
        let found = try speech(p, none: true)
        #expect(times(found) == [[10, 14]] && !found.guessed && found.note { $0 } == nil)
    }

    @Test func footageNobodyListenedToIsNamed() throws {
        let p = project { p, _ in p.cuts.append(Cut(id: "c2", source: "b", in: 0, out: 5)) }
        let found = try speech(p)
        #expect(found.unknown == ["b"] && found.spans.count == 2 && found.note { $0 + ".mov" }?.contains("b.mov") == true)
        // A transcript of the timeline heard everything.
        var all = transcript
        all.ofEditedTimeline = true
        #expect(try speech(p, all).unknown.isEmpty)
    }

    /// `eday transcribe --timeline` ties the words of an imported narration to the clip above it.
    @Test func wordsOfANarrationOverSilentFootageCount() throws {
        var all = transcript
        all.ofEditedTimeline = true
        let p = project { _, mix in mix.camera.muted = true; mix.tracks.append(track("narration", 6)) }
        #expect(times(try speech(p, all)) == [[1, 2]])
        #expect(try speech(p).spans.isEmpty)
    }

    // MARK: - The curve

    private func curve(_ spans: [(Double, Double)], by: Double = 20, duration: Double = 60) -> DuckCurve {
        DuckCurve(HeardSpeech(spans: spans.map { .init($0.0, $0.1) }), by: by, duration: duration)
    }

    @Test func itIsDownBeforeTheFirstWordAndComesUpSlowly() {
        let duck = curve([(10, 12)])
        #expect(duck.gain(at: 9.7) == 1 && abs(duck.gain(at: 9.85) - 0.55) < 1e-9 && abs(duck.gain(at: 10) - 0.1) < 1e-9)
        #expect(duck.gain(at: 12.4) == duck.bottom && abs(duck.gain(at: 12.95) - 0.55) < 1e-9 && abs(duck.gain(at: 13.4) - 1) < 1e-9)
        #expect(duck.gain(at: 0) == 1 && duck.gain(at: 59) == 1)
    }

    @Test func itDoesNotPumpInPausesOrAtTheEnds() {
        let duck = curve([(1, 5), (7.4, 9), (11.6, 12), (57, 58)])
        for t in stride(from: 0.0, through: 9.5, by: 0.05) { #expect(duck.gain(at: t) == duck.bottom) }
        #expect(duck.gain(at: 11) > 0.9)
        #expect(duck.gain(at: 59.99) == duck.bottom)
    }

    @Test func randomSpeechIsNeverDrownedAndNeverJumps() {
        var random = TimelineEditPropertyTests.Seeded(state: 7)
        for _ in 0..<200 {
            var t = 0.0, spans: [(Double, Double)] = []
            for _ in 0..<Int.random(in: 0...12, using: &random) {
                t += Double.random(in: 0...6, using: &random)
                let end = t + Double.random(in: 0.05...4, using: &random)
                spans.append((t, end))
                t = end
            }
            let duck = curve(spans, by: Double.random(in: 1...40, using: &random), duration: t + Double.random(in: 0...5, using: &random))
            for (a, b) in spans { for at in [a, (a + b) / 2, b] { #expect(abs(duck.gain(at: at) - duck.bottom) < 1e-9) } }
            var last = duck.gain(at: -1)
            for i in 0..<Int((t + 6) * 100) {
                let now = duck.gain(at: Double(i) / 100)
                #expect(now >= duck.bottom - 1e-9 && now <= 1)
                if i > 0 { #expect(abs(now - last) <= 0.01 / DuckCurve.attack + 1e-9) }
                last = now
            }
        }
    }

    // MARK: - All together

    /// The straight steps meet each other and stay within a thousandth or so of the real curve.
    @Test func stepsFollowTheProductOfEverything() {
        var random = TimelineEditPropertyTests.Seeded(state: 11)
        for _ in 0..<150 {
            func some(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &random) }
            let keys = (0..<Int.random(in: 0...6, using: &random)).map { _ in VolumeKeyframe(time: some(-2...25), gainDB: some(-60...0)) }
            let duck = curve([(some(0...5), some(5...8)), (some(12...14), some(14...20))])
            let shape = TrackEnvelope(start: 1, length: 20, fades: ClipFades(fadeIn: some(0...10), fadeOut: some(0...10)), volume: keys, duck: duck)
            let first = some(1...8), last = some(9...21), output = some(0...10), speed = some(0.5...2)
            let steps = shape.steps(from: first, to: last, output: output, speed: speed)
            #expect(steps.first?.from == first && steps.last?.to == last && steps.count < 400)
            for (a, b) in zip(steps, steps.dropFirst()) { #expect(a.to == b.from && abs(a.end - b.start) < 1e-9) }
            for step in steps {
                #expect(step.to > step.from && (0...1).contains(step.start) && (0...1).contains(step.end))
                let middle = (step.from + step.to) / 2
                #expect(abs(shape.gain(at: middle, output: output + (middle - first) / speed) - (step.start + step.end) / 2) < 0.002)
            }
        }
        #expect(TrackEnvelope(start: 0, length: 9, fades: nil).steps(from: 0, to: 9, output: 0).isEmpty)
    }

    @Test func linkedSoundFindsItsTimesThroughTheClip() {
        let map = TimelineMap(cuts: [Cut(id: "c", source: "a", in: 4, out: 8), Cut(id: "d", source: "a", in: 10, out: 14)])
        let mic = track("Mic", 30, at: 1, linked: "a"), song = track("Song", 5, at: 2) { $0.trimIn = 1 }
        #expect(mic.recordingTime(atOutput: 5, map: map) == 10 && mic.outputTime(ofRecording: 10, map: map) == 5 && mic.outputTime(ofRecording: 8, map: map) == nil)
        #expect(song.recordingTime(atOutput: 4, map: map) == 2 && song.recordingTime(atOutput: 2.5, map: map) == nil && song.recordingTime(atOutput: 8, map: map) == nil)
        #expect(song.outputTime(ofRecording: 0.5, map: map) == nil && song.outputTime(ofRecording: 3, map: map) == 5)
    }
}
