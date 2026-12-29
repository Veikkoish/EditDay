import Foundation
import Testing
@testable import EditDayCore

/// What a finished video says about how somebody edits, and what is kept of it.
@Suite struct CreatorStyleModelTests {
    /// Sentences of four words with pauses between them that go from 0.1 to 1.3 s.
    static func speech(source: String? = nil) -> [Word] {
        var words: [Word] = [], t = 0.8
        for i in 0..<14 {
            for n in 0..<4 { words.append(Word(text: "secretword\(i)x\(n)", start: t, end: t + 0.25)); t += 0.3 }
            t += -0.05 + 0.1 + Double(i % 7) * 0.2
        }
        return words
    }

    static func finished(_ options: RoughcutOptions) -> (Project, WordTranscript) {
        let words = speech(), length = (words.last?.end ?? 0) + 1
        var p = Project.new(id: "secret-project", title: "Secret title")
        p.sources = [Source(id: "secretsource", mediaId: "sha256:secretmedia", path: "media/secret.mp4", role: .talent, duration: length,
                            display: PixelSize(width: 1920, height: 1080))]
        p.cuts = Roughcut.plan(words: words, silences: nil, sourceId: "secretsource", sourceDuration: length, options: options).cuts
        return (p, WordTranscript(engine: "fake", source: "secretsource", words: words))
    }

    static func parts(_ p: Project, _ words: WordTranscript, captions: CaptionDefault? = nil) -> StyleParts {
        let timeline = TimelineBuilder.buildDetailed(project: p, words: words, captions: nil, style: .default).timeline
        return StyleReader.parts(of: p, timeline: timeline, words: words, captions: captions)
    }

    @Test(arguments: [(0.05, 0.08, 0.35), (0.1, 0.15, 0.6), (0.2, 0.3, 0.8)])
    func pacingIsWhatTheCutsWereMadeWith(before: Double, after: Double, pause: Double) throws {
        let made = StylePacing(before: before, after: after, longestPause: pause).applied(to: .default)
        let (p, words) = Self.finished(made)
        let pacing = try #require(Self.parts(p, words).pacing)
        #expect(abs(pacing.before - before) < 0.02 && abs(pacing.after - after) < 0.02, "\(pacing)")
        // The video shows it to the nearest pause: they are 0.2 s apart.
        #expect(pacing.longestPause <= pause + 0.02 && pacing.longestPause > pause - 0.2, "\(pacing)")
        // Cutting the same words with it gives the same video.
        let again = Roughcut.plan(words: words.words, silences: nil, sourceId: "secretsource", sourceDuration: p.sources[0].duration, options: pacing.applied(to: .default))
        #expect(again.cuts.count == p.cuts.count)
        #expect(zip(again.cuts, p.cuts).allSatisfy { abs($0.in - $1.in) < 0.03 && abs($0.out - $1.out) < 0.03 })
    }

    @Test func oneLongPauseKeptOnPurposeIsNoHabit() {
        #expect(StyleReader.longestPause(left: [0.2, 0.3, 0.4, 2.5], removed: [0.7, 0.8, 0.9]).map { $0 < 0.5 } == true)
        #expect(StyleReader.longestPause(left: [0.2, 0.3], removed: []) == 0.3)
    }

    @Test func nonsensePacingStaysWithinBounds() {
        let options = StylePacing(before: .nan, after: 90, longestPause: -4).applied(to: .default)
        #expect(options.padBefore == RoughcutOptions.default.padBefore && options.padAfter == StylePacing.edge.upperBound)
        #expect(options.maxGap >= options.keepGap && options.minCut > 0)
    }

    @Test func uncutVideoSaysNothing() {
        var (p, words) = Self.finished(.default)
        p.cuts = []
        let parts = Self.parts(p, words)
        #expect(parts.pacing == nil && parts.transitions == nil && parts.overlays == nil && parts.color == nil && parts.audio == nil && parts.captions == nil)
        #expect(parts.framing?.punchIn == nil && parts.framing?.picture == StyleFraming.middle)
        #expect(parts.format?.edit == FormatEdit(shape: .vertical, rate: .fps30))
    }

    @Test func pictureRules() throws {
        var (p, words) = Self.finished(.default)
        let n = p.cuts.count
        try #require(n >= 6)
        for i in p.cuts.indices {
            p.cuts[i].crop = Crop.following(true, nil)
            if i % 2 == 1 { p.cuts[i].punchIn = PunchIn(scale: 1.2, x: 0.123456, y: 0.4) }
            if i % 3 == 0, i > 0 { p.cuts[i].transition = ClipTransition(.dip, seconds: 0.5, color: "#112233") }
        }
        var parts = Self.parts(p, words)
        #expect(parts.framing?.picture == StyleFraming.face && parts.framing?.punchIn == StyleFraming.alternate && parts.framing?.punchInScale == 1.2)
        #expect(parts.transitions == StyleTransitions(every: 3, transition: ClipTransition(.dip, seconds: 0.5, color: "#112233")))
        // One dissolve in a long video is a moment, not a rule.
        for i in p.cuts.indices {
            p.cuts[i].transition = i == 1 ? ClipTransition(.dissolve) : nil
            p.cuts[i].crop = Crop.fitting(true, nil)
            p.cuts[i].backdrop = ClipBackdrop(strength: 0.7)
            p.cuts[i].punchIn = nil
        }
        parts = Self.parts(p, words)
        #expect(parts.transitions == nil)
        #expect(parts.framing?.picture == StyleFraming.fit && parts.framing?.backdrop == ClipBackdrop(strength: 0.7) && parts.framing?.punchIn == StyleFraming.none)
        for i in p.cuts.indices { p.cuts[i].transition = nil }
        #expect(Self.parts(p, words).transitions == StyleTransitions(every: 0))
    }

    /// A project full of recognisable content; none of it may be in the style.
    @Test func nothingOfTheVideoItselfIsKept() throws {
        var (p, words) = Self.finished(.default)
        for i in p.cuts.indices {
            p.cuts[i].punchIn = i % 2 == 1 ? PunchIn(x: 0.123456, y: 0.654321) : nil
            p.cuts[i].highlights = [PictureHighlight(id: "secrethighlight", rect: .full, start: 1, end: 2)]
        }
        p.captions.keywords = [.init(start: 1, text: "secretkeyword")]
        p.captions.overrides = [.init(card: 0, text: "secretoverride")]
        p.cutaways = (0..<3).map { i in
            var c = Cutaway(id: "secretoverlay\(i)", start: .t(Double(i)), end: .t(Double(i) + 1), kind: .photo, asset: "assets/secret\(i).png")
            c.animateIn = OverlayAnimation(.pop, seconds: 0.3)
            c.fades = ClipFades(fadeIn: 0.2, fadeOut: 0.4)
            c.name = "secretname"
            return c
        }
        var mix = ProjectAudio(), music = ProjectAudioTrack(id: UUID(), name: "secretmusic", asset: "assets/audio/secret.m4a", referenceSource: nil, offset: 0)
        music.duck = AudioDuck(by: 15)
        mix.tracks = [music]
        mix.camera.gainDB = -6
        mix.camera.muted = true
        mix.loudness = -16
        p.audioMix = mix
        p.grade = ColorAdjust()
        p.grade?.extras["lut"] = .object(["amount": .number(0.5)])
        var look = CaptionStyle.default
        look.highlight = .box
        let parts = Self.parts(p, words, captions: CaptionDefault(preset: "word-box", style: look))
        #expect(parts.known == Set(StylePart.allCases))
        #expect(parts.overlays == StyleOverlays(animateIn: OverlayAnimation(.pop, seconds: 0.3), fades: ClipFades(fadeIn: 0.2, fadeOut: 0.4)))
        #expect(parts.audio?.duck == AudioDuck(by: 15) && parts.audio?.mix.camera.muted == false && parts.audio?.mix.loudness == -16)
        #expect(parts.color?.extras["lut"] != nil, "settings of a newer version come along")
        let text = String(decoding: try JSONEncoder().encode(CreatorStyle(name: "Mine", parts: parts)), as: UTF8.self)
        #expect(!text.lowercased().contains("secret") && !text.contains("0.123456") && !text.contains("0.654321") && !text.contains(music.id.uuidString), "\(text)")
    }

    @Test func fieldsOfOtherVersions() throws {
        let newer = """
            {"version": 3, "name": "Mine", "mood": "calm", "parts": {"music": {"genre": "x"}, "pacing": {"before": 0.1, "after": 0.2, "longestPause": 0.5, "breath": 1},
             "framing": {"picture": "orbit", "tilt": 2}, "transitions": {"every": 2, "transition": {"kind": "melt", "seconds": 0.5}, "beat": true},
             "overlays": {"spin": 1}, "format": {"shape": "2:1", "hdr": true},
             "audio": {"mix": {"camera": {"gainDB": -3, "muted": true}, "room": {"size": 2}}, "gate": 1}}}
            """
        let style = try JSONDecoder().decode(CreatorStyle.self, from: Data(newer.utf8)), out = try JSONEncoder().encode(style)
        #expect(try JSONDecoder().decode(CreatorStyle.self, from: out) == style)
        let json = try JSONDecoder().decode(JSONValue.self, from: out), parts = try #require(json["parts"])
        #expect(json["mood"] == .string("calm") && json["version"]?.intValue == 3 && parts["music"]?["genre"] == .string("x"))
        #expect(parts["pacing"]?["breath"] != nil && parts["framing"]?["tilt"] != nil && parts["transitions"]?["beat"] != nil && parts["overlays"]?["spin"] != nil)
        #expect(parts["format"]?["hdr"] != nil && parts["audio"]?["gate"] != nil && parts["audio"]?["mix"]?["room"]?["size"]?.intValue == 2)
        #expect(style.parts.audio?.mix.camera.gainDB == -3 && style.parts.audio?.mix.camera.muted == false && style.parts.format?.edit == FormatEdit())
        // The least there can be.
        let bare = try JSONDecoder().decode(CreatorStyle.self, from: Data(#"{"name": "Bare"}"#.utf8))
        #expect(bare.parts.known.isEmpty && bare.version == 1)
    }

    @Test func tracksAndAMutedCameraStay() {
        var saved = ProjectAudio(), old = ProjectAudio()
        saved.loudness = -14
        old.camera.muted = true
        old.tracks = [ProjectAudioTrack(id: UUID(), name: "Mic", asset: "a", referenceSource: "a", offset: 0)]
        let mix = StyleAudio(mix: saved).applied(to: old)
        #expect(mix.tracks == old.tracks && mix.camera.muted && mix.loudness == -14)
    }
}
