import AVFoundation
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// Speed ramps in the composition itself: which frame shows when, and what is heard.
@Suite(.heavyMedia, .enabled(if: renderHasFFmpeg)) struct SpeedRampRenderTests {
    private static func segment(_ source: String, _ from: Double, _ to: Double, at: Double = 0, speed: Double = 1, _ ramp: SpeedRamp?) -> RenderTimeline.Segment {
        var segment = RenderTimeline.Segment(sourceId: source, sourceIn: from, sourceOut: to, outputStart: at, includeAudio: nil, speed: speed)
        segment.ramp = ramp
        return segment
    }
    private static func timeline(_ segments: [RenderTimeline.Segment]) -> RenderTimeline {
        var list = segments
        for i in list.indices { list[i].cutID = "c\(i)" }
        return RenderTimeline(width: 90, height: 160, fps: 30, segments: list, captions: [])
    }
    private static func build(_ timeline: RenderTimeline, _ more: [String: URL] = [:]) async throws -> BuiltComposition {
        let footage = try TransitionRenderTests.shared.get()
        return try await TransitionRenderTests.build(timeline, ["n": footage.counted, "a": footage.takes].merging(more) { $1 })
    }

    /// Asked for in any order, each output frame is the frame of the recording the map says, and the motion never goes back or jumps.
    @Test(arguments: SpeedRampPreset.allCases, [1.0, 1.7]) func everyFrameIsTheRightOne(_ preset: SpeedRampPreset, _ speed: Double) async throws {
        let whole = TransitionRenderTests.generator(try await Self.build(Self.timeline([Self.segment("n", 0, 4, nil)])))
        var looks: [Int] = []
        for n in 0..<120 { looks.append(TransitionRenderTests.color(try await TransitionRenderTests.frame(whole, n)).g) }
        let clip = Self.segment("n", 0.35, 3.7, at: 0.5, speed: speed, preset.ramp(from: 0.35, to: 3.7))
        let timeline = Self.timeline([Self.segment("n", 0, 0.5, nil), clip, Self.segment("n", 1, 1.5, at: clip.outputEnd, nil)])
        let built = try await Self.build(timeline), generator = TransitionRenderTests.generator(built)
        #expect(abs(built.duration.seconds - clip.outputEnd - 0.5) < 1e-4 && built.joinRanges.count == 3)
        let frames = Int(built.duration.seconds * 30)
        for n in (0..<frames).shuffled() {
            let at = Double(n) / 30, segment = try #require(timeline.segments.last { $0.outputStart <= at + 1e-6 })
            let second = segment.pace.source(from: segment.sourceIn, after: at - segment.outputStart)
            // On the very edge of a frame either side is right.
            let right = Set([second - 1e-4, second + 1e-4].map { looks[min(119, max(0, Int($0 * 30)))] })
            let shown = TransitionRenderTests.color(try await TransitionRenderTests.frame(generator, n)).g
            #expect(right.contains(shown), "\(preset) frame \(n): \(shown), not \(right)")
        }
    }

    /// Two halves of a clip are one run, and draw and sound exactly as before.
    @Test func aSplitChangesNothing() async throws {
        let ramp = SpeedRampPreset.slowMiddle.ramp(from: 0, to: 4), whole = Self.segment("a", 0, 4, ramp)
        let middle = whole.pace.source(from: 0, after: 77.0 / 30)
        let split = [Self.segment("a", 0, middle, ramp), Self.segment("a", middle, 4, at: 77.0 / 30, ramp)]
        let one = try await Self.build(Self.timeline([whole])), two = try await Self.build(Self.timeline(split))
        #expect(two.joinRanges == one.joinRanges)
        let count = Int(one.duration.seconds * 48_000)
        #expect(try await AudioPass.read(one, frames: count) == AudioPass.read(two, frames: count))
        let (a, b) = (TransitionRenderTests.generator(one), TransitionRenderTests.generator(two))
        for n in [0, 40, 76, 77, 78, 120] { #expect(TransitionRenderTests.same(try await TransitionRenderTests.frame(a, n), try await TransitionRenderTests.frame(b, n))) }
    }

    /// A tone keeps its pitch and its loudness through every preset, without a gap or a click, and what is said stays with its picture.
    @Test(arguments: SpeedRampPreset.allCases) func theSoundIsWholeAndInTime(_ preset: SpeedRampPreset) async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tone = dir.appendingPathComponent("tone.mov"), ticks = dir.appendingPathComponent("ticks.mov")
        for (url, sound) in [(tone, "aevalsrc=0.3*sin(2*PI*220*t)+0.1*sin(2*PI*660*t)|0.2*sin(2*PI*330*t):s=48000:d=8"),
                             (ticks, "aevalsrc=if(lt(mod(t\\,0.5)\\,0.03)\\,0.8*sin(2*PI*900*t)\\,0):s=44100:d=8")] {
            try RenderTestSupport.run(["-f", "lavfi", "-i", "color=c=black:s=64x64:r=30:d=8", "-f", "lavfi", "-i", sound,
                                       "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "pcm_s16le", url.path])
        }
        let clip = Self.segment("t", 0.5, 7.5, preset.ramp(from: 0.5, to: 7.5))
        let count = Int(clip.duration * 48_000)
        let built = try await Self.build(Self.timeline([clip]), ["t": tone])
        #expect(built.audioChannels == 2)
        let sound = try await AudioPass.read(built, frames: count)
        let left = stride(from: 0, to: sound.count, by: 2).map { sound[$0] }
        var levels: [Float] = []
        for start in stride(from: 960, to: left.count - 2400, by: 480) {
            levels.append((left[start..<start + 1440].reduce(0) { $0 + $1 * $1 } / 1440).squareRoot())
        }
        let (low, high) = (levels.min() ?? 0, levels.max() ?? 0)
        #expect(low > 0.19 && high < 0.25, "\(preset) loudness \(low)–\(high)")
        // The steepest the tone itself gets is 0.055 a sample.
        let step = zip(left.dropFirst(400), left.dropFirst(401)).dropLast(400).map { abs($0 - $1) }.max() ?? 1
        #expect(step < 0.07, "\(preset) click \(step)")
        for part in stride(from: 4800, to: left.count - 48_000, by: 24_000) {
            // Rising crossings of the lowest tone, over half a second.
            var crossings = 0
            for i in part..<part + 24_000 where left[i] <= 0 && left[i + 1] > 0 { crossings += 1 }
            #expect(abs(crossings - 110) <= 3, "\(preset) pitch at \(part): \(crossings * 2) Hz")
        }

        let heard = try await AudioPass.read(try await Self.build(Self.timeline([clip]), ["t": ticks]), frames: count)
        #expect(heard.count == count)
        for k in 2..<15 {
            let second = Double(k) / 2, from = Int(clip.pace.length(from: 0.5, to: second) * 48_000)
            guard from > 5000, from + 9000 < count else { continue }
            let first = (from - 5000..<from + 9000).first { abs(heard[$0]) > 0.15 } ?? 0
            #expect(abs(first - from) < 48 * 16, "\(preset) tick at \(second): \((first - from) / 48) ms off")
        }
    }

    /// From far into a recording, as real clips are, in the formats cameras and microphones write.
    @Test(arguments: ["pcm_s16le", "aac"], [44_100, 48_000]) func theSoundIsInTimeFarIntoARecording(_ codec: String, _ rate: Int) async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("ticks.mov")
        try RenderTestSupport.run(["-f", "lavfi", "-i", "color=c=black:s=64x64:r=30:d=12", "-f", "lavfi", "-i",
                                   "aevalsrc=if(lt(mod(t\\,0.5)\\,0.03)\\,0.8*sin(2*PI*900*t)\\,0):s=\(rate):d=12",
                                   "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", codec, "-b:a", "128k", url.path])
        for start in [3.37, 6.013] {
            let clip = Self.segment("t", start, start + 5, SpeedRampPreset.slowMiddle.ramp(from: start, to: start + 5))
            var mix = ProjectAudio()
            mix.camera.muted = true
            mix.tracks = [ProjectAudioTrack(id: UUID(), name: "mic", asset: "ticks.mov", referenceSource: "t", offset: 0.25)]
            let count = Int(clip.duration * 48_000)
            for (offset, audio) in [(0.0, nil), (0.25, mix)] {
                let built = try await CompositionBuilder.build(timeline: Self.timeline([clip]), sources: ["t": url], renderID: UUID(), audio: audio, projectDir: dir)
                let heard = try await AudioPass.read(built, frames: count)
                for k in Int(start * 2) + 2..<Int(start * 2) + 9 {
                    let from = Int(clip.pace.length(from: start, to: Double(k) / 2 + offset) * 48_000)
                    let first = (from - 4000..<from + 9000).first { abs(heard[$0]) > 0.15 } ?? 0
                    #expect(abs(first - from) < 48 * 16, "\(start) mic \(offset) tick \(k): \((first - from) / 48) ms off")
                }
            }
        }
    }

    @Test func oldSoundsGo() throws {
        let dir = try RenderTestSupport.tempDir(), files = FileManager.default
        defer { try? files.removeItem(at: dir) }
        for (name, age) in [("now", 0.0), ("soon", 1800), ("hours", 7200), ("day", 90_000), ("week", 700_000)] {
            let url = dir.appendingPathComponent(name)
            try Data(count: 100).write(to: url)
            try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
        }
        RampSound.removeOld(in: dir, limit: 1000)
        #expect(Set(try files.contentsOfDirectory(atPath: dir.path)) == ["now", "soon", "hours", "day"])
        RampSound.removeOld(in: dir, limit: 300)
        #expect(Set(try files.contentsOfDirectory(atPath: dir.path)) == ["now", "soon", "hours"])
        RampSound.removeOld(in: dir, limit: 0)
        #expect(Set(try files.contentsOfDirectory(atPath: dir.path)) == ["now", "soon"])
    }

    /// A person cut out of a ramped clip: the matte is the one of the frame that shows.
    @Test func theCutoutKeepsUp() async throws {
        let footage = try TransitionRenderTests.shared.get(), matte = footage.dir.appendingPathComponent("matte-\(UUID().uuidString).mp4")
        // The person is on the left until second 2 of the recording, then on the right.
        try RenderTestSupport.run(["-f", "lavfi", "-i", "color=c=black:s=90x160:r=30:d=6,geq=lum='if(lt(T,2),if(lt(X,45),235,16),if(lt(X,45),16,235))':cb=128:cr=128",
                                   "-c:v", "libx264", "-g", "300", "-crf", "8", "-pix_fmt", "yuv420p", matte.path])
        let clip = Self.segment("a", 0.5, 3.5, SpeedRampPreset.slowMiddle.ramp(from: 0.5, to: 3.5))
        var timeline = Self.timeline([clip])
        timeline.compositionSections = [CompositionSection(startMs: 0, endMs: Int(clip.duration * 1000), mode: .cutout, colorHex: "#0000FF")]
        let generator = TransitionRenderTests.generator(try await TransitionRenderTests.build(timeline, ["a": footage.takes], cutout: CutoutInput(mattes: ["a": matte], background: nil)))
        let turn = clip.pace.length(from: 0.5, to: 2) * 30, frame = Int(turn.rounded(.up))
        for n in [2, 20, frame - 2, frame + 1, frame + 20, Int(clip.duration * 30) - 2] {
            let image = try await TransitionRenderTests.frame(generator, n)
            let backdrop = Double(n) < turn ? TransitionRenderTests.color(image, 0.8) : TransitionRenderTests.color(image, 0.2)
            let person = Double(n) < turn ? TransitionRenderTests.color(image, 0.2) : TransitionRenderTests.color(image, 0.8)
            #expect(backdrop.b > 200 && person.b < 100, "frame \(n) of \(turn): \(person) \(backdrop)")
        }
    }

    /// Reading waits for the system: many at once on Swift's own threads, and nothing moved again.
    @Test(.timeLimit(.minutes(1))) func manyAtOnceDoNotStopEachOther() async throws {
        let asset = AVURLAsset(url: try TransitionRenderTests.shared.get().takes), ramp = SpeedRampPreset.easeIn.ramp(from: 0, to: 4)
        try await withThrowingTaskGroup(of: Double.self) { group in
            for n in 0..<60 {
                group.addTask { try await RampSound.file(of: asset, pace: Pace(speed: 1 + Double(n) / 100, ramp: ramp), from: 0, to: 4).load(.duration).seconds }
            }
            for try await seconds in group { #expect(seconds > 1) }
        }
    }

    /// A linked microphone that starts later than the camera, under a fade and at twice the speed.
    @Test func aLinkedMicrophoneFollows() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try RenderTestSupport.run(["-f", "lavfi", "-i", "aevalsrc=if(lt(mod(t\\,0.5)\\,0.03)\\,0.8*sin(2*PI*900*t)\\,0):s=48000:d=3", dir.appendingPathComponent("mic.wav").path])
        var mix = ProjectAudio()
        mix.tracks = [ProjectAudioTrack(id: UUID(), name: "mic", asset: "mic.wav", referenceSource: "n", offset: 0.75)]
        mix.camera.muted = true
        let clip = Self.segment("n", 0.5, 3.5, speed: 2, SpeedRampPreset.fastMiddle.ramp(from: 0.5, to: 3.5))
        let built = try await CompositionBuilder.build(timeline: Self.timeline([clip]), sources: ["n": try TransitionRenderTests.shared.get().counted],
                                                       renderID: UUID(), audio: mix, projectDir: dir)
        let count = Int(clip.duration * 48_000), heard = try await AudioPass.read(built, frames: count)
        // Divided in the middle it sounds the same.
        let at = 20.0 / 30, middle = clip.pace.source(from: 0.5, after: at)
        var (first, second) = (clip, clip)
        (first.sourceOut, second.sourceIn, second.outputStart) = (middle, middle, at)
        let split = try await CompositionBuilder.build(timeline: Self.timeline([first, second]), sources: ["n": try TransitionRenderTests.shared.get().counted],
                                                       renderID: UUID(), audio: mix, projectDir: dir)
        #expect(try await AudioPass.read(split, frames: count) == heard)
        for k in 1..<5 {
            let from = Int(clip.pace.length(from: 0.5, to: 0.75 + Double(k) / 2) * 48_000)
            guard from + 3000 < count else { continue }
            let first = (max(0, from - 1500)..<from + 1500).first { abs(heard[$0]) > 0.15 } ?? 0
            // Up to four times as fast here, so a piece of sound covers more.
            #expect(abs(first - from) < 48 * 20, "tick \(k): \((first - from) / 48) ms off")
        }
    }

    /// A transition holds the frame that a plain cut would show, also where the speed changes at the clip's edge.
    @Test func transitionsBesideARamp() async throws {
        var second = Self.segment("a", 4, 6, at: 0, SpeedRampPreset.easeIn.ramp(from: 4, to: 6))
        let first = Self.segment("a", 0, 2, SpeedRampPreset.easeOut.ramp(from: 0, to: 2))
        second.outputStart = first.outputEnd
        second.transition = ClipTransition(.dissolve, seconds: 0.6)
        let generator = TransitionRenderTests.generator(try await Self.build(Self.timeline([first, second]))), join = Int(first.outputEnd * 30)
        for n in join - 9...join + 9 {
            let (px, w, h) = RenderTestSupport.rgba(try await TransitionRenderTests.frame(generator, n))
            #expect(!stride(from: 0, to: w * h * 4, by: 4).contains { px[$0 + 1] > 70 }, "frame \(n) shows the removed take")
        }
    }

    /// Footage that ends before the clip does leaves the rest black, as it always did.
    @Test func footageThatIsMissing() async throws {
        let clip = Self.segment("n", 3, 6, SpeedRampPreset.slowMiddle.ramp(from: 3, to: 6))
        let built = try await Self.build(Self.timeline([clip]))
        #expect(abs(built.duration.seconds - clip.duration) < 1e-3)
        _ = try await TransitionRenderTests.frame(TransitionRenderTests.generator(built), 10)
    }
}
