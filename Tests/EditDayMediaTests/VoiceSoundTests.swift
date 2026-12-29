import AVFoundation
import Accelerate
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// The enhanced voice as a file, and as it plays in the edit.
@Suite(.heavyMedia, .enabled(if: renderHasFFmpeg)) struct VoiceSoundTests {
    /// A clip whose sound is the given one, coded as cameras do.
    private static func video(_ dir: URL, _ voice: [Float], rate: Int, name: String = "camera.mp4", more: [String] = []) throws -> URL {
        let wav = try AudioSilenceTests.writeWAV(voice, sampleRate: 48_000), url = dir.appendingPathComponent(name)
        defer { try? FileManager.default.removeItem(at: wav) }
        let seconds = Double(voice.count) / 48_000
        try RenderTestSupport.run(["-f", "lavfi", "-i", "color=c=black:s=64x64:r=30:d=\(seconds)"] + more + ["-i", wav.path, "-map", "0:v", "-map", "1:a",
                                   "-c:v", "libx264", "-pix_fmt", "yuv420p", "-ar", "\(rate)", "-c:a", "aac", "-b:a", "192k", url.path])
        return url
    }

    /// By how many frames `b` is later than `a`: where they are most alike. For hiss: a buzz changes its shape in the equaliser.
    static func lag(_ a: [Float], _ b: [Float], reach: Int = 200) -> Int {
        let from = 40_000, count = min(a.count, b.count, 200_000) - reach - from
        let alike = (-reach...reach).map { shift in
            a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { b in
                vDSP.dot(UnsafeBufferPointer(rebasing: a[from..<from + count]), UnsafeBufferPointer(rebasing: b[from + shift..<from + shift + count]))
            } }
        }
        return (alike.indices.max { alike[$0] < alike[$1] } ?? 0) - reach
    }

    private static func forget(_ files: URL?...) { for case let file? in files { try? FileManager.default.removeItem(at: file) } }

    @Test(arguments: [44_100, 48_000]) func everythingStaysInPlaceInTheEdit(_ rate: Int) async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let voice = VoiceEnhancerTests.speech(seconds: 7, hiss: true), camera = try Self.video(dir, voice, rate: rate)
        // A microphone that began half a second after the camera, and music.
        let mic = try AudioSilenceTests.writeWAV(Array(voice[24_000...]), sampleRate: 48_000), music = try AudioSilenceTests.writeWAV(VoiceEnhancerTests.tone(440, seconds: 7), sampleRate: 48_000)
        for (from, name) in [(mic, "mic.wav"), (music, "music.wav")] { try FileManager.default.moveItem(at: from, to: dir.appendingPathComponent(name)) }
        var parts: [Double] = []
        let progress = Recorder()
        var files = VoiceFiles()
        let linked = ProjectAudioTrack(id: UUID(), name: "mic", asset: "mic.wav", referenceSource: "a", offset: 0.5)
        let song = ProjectAudioTrack(id: UUID(), name: "song", asset: "music.wav", referenceSource: nil, offset: 0)
        files.sources["a"] = try await VoiceSound.make(of: camera, amount: 0.5) { progress.add($0) }
        files.tracks[linked.id] = try await VoiceSound.make(of: dir.appendingPathComponent("mic.wav"), amount: 0.5)
        defer { Self.forget(files.sources["a"], files.tracks[linked.id]) }
        parts = progress.values
        #expect(parts == parts.sorted() && parts.last == 1 && parts.count >= 14)

        let ramp = SpeedRamp([.init(time: 1, speed: 1), .init(time: 4, speed: 1.6)])
        for (speed, changing) in [(1.0, false), (1.5, false), (1.0, true)] {
            var a = RenderTimeline.Segment(sourceId: "a", sourceIn: 0.7, sourceOut: 3, outputStart: 0, includeAudio: nil, speed: speed)
            if changing { a.ramp = ramp }
            var b = RenderTimeline.Segment(sourceId: "a", sourceIn: 3.4, sourceOut: 6.8, outputStart: a.outputEnd, includeAudio: nil, speed: speed)
            if changing { b.ramp = ramp }
            let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [a, b], captions: []), frames = Int(b.outputEnd * 48_000)
            for tracks in [[], [linked], [song]] {
                var audio = ProjectAudio()
                audio.tracks = tracks
                audio.camera.muted = !tracks.isEmpty
                func sound(_ voice: VoiceFiles) async throws -> [Float] {
                    let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": camera], renderID: UUID(), audio: audio, projectDir: dir, voice: voice)
                    return try await AudioPass.read(built, frames: frames)
                }
                let plain = try await sound(VoiceFiles()), clear = try await sound(files), what = "\(rate) Hz, speed \(speed), ramp \(changing), \(tracks.map(\.name))"
                if tracks.first?.name == "song" { #expect(plain == clear); continue }
                // At another speed the pieces are fitted to the sound they are made of, up to 10 ms either way (AVFoundation, `RampSound`).
                let stretched = changing || speed != 1, lag = Self.lag(plain, clear, reach: stretched ? 700 : 200)
                #expect(abs(lag) <= (stretched ? 480 : 0), "\(what): \(lag) frames")
                #expect(plain != clear && plain.count == clear.count)
                // Only part of the recording plays, so its loudness is not matched exactly.
                #expect(abs(VoiceEnhancerTests.loudness(clear) - VoiceEnhancerTests.loudness(plain)) < 1, "\(what)")
            }
        }
    }

    /// Made in seconds with a limiter for each, the file is what the whole sound gives at once, and exactly as long.
    @Test func theFileIsTheWholeSound() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let voice = VoiceEnhancerTests.speech(seconds: 7.31, level: 0.3), file = try AudioSilenceTests.writeWAV(voice, sampleRate: 48_000)
        defer { try? FileManager.default.removeItem(at: file) }
        let made = try #require(try await VoiceSound.make(of: file, amount: 1))
        defer { Self.forget(made) }
        #expect(VoiceSound.existing(of: file, amount: 1) == made && VoiceSound.existing(of: file, amount: 0.99) == nil)
        let out = try await AudioFileReader.readFloat(url: made)
        // The WAV is 16 bit too.
        let whole = try VoiceEnhancer.process(try await AudioFileReader.readFloat(url: file).samples, channels: 1, amount: 1)
        #expect(out.samples.count == voice.count && out.sampleRate == 48_000)
        #expect(zip(out.samples, whole).allSatisfy { abs($0 - $1) < 2e-3 })
        #expect(LoudnessMeter.measure(samples: out.samples, sampleRate: 48_000, channels: 1).truePeakDBTP < -0.25)
        // Another file in the same place is another sound.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: file.path)
        #expect(VoiceSound.existing(of: file, amount: 1) == nil)
    }

    /// Sound that begins after the picture keeps its place.
    @Test func aLateSoundStaysLate() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let camera = try Self.video(dir, VoiceEnhancerTests.speech(seconds: 6, hiss: true), rate: 48_000, more: ["-itsoffset", "0.7"])
        let made = try #require(try await VoiceSound.make(of: camera, amount: 0.5))
        defer { Self.forget(made) }
        let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 6, outputStart: 0)], captions: [])
        var voice = VoiceFiles()
        voice.sources["a"] = made
        var heard: [[Float]] = []
        for files in [VoiceFiles(), voice] {
            heard.append(try await AudioPass.read(try await CompositionBuilder.build(timeline: timeline, sources: ["a": camera], renderID: UUID(), voice: files), frames: 280_000))
        }
        #expect(Self.lag(heard[0], heard[1]) == 0)
        // The coder begins a little early.
        #expect(heard.allSatisfy { VoiceEnhancerTests.rms($0[..<30_000]) < -70 && VoiceEnhancerTests.rms($0[36_000..<44_000]) > -50 })
    }

    @Test func cancellingLeavesNothingAndSilenceIsNoError() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try AudioSilenceTests.writeWAV(VoiceEnhancerTests.speech(seconds: 20), sampleRate: 48_000)
        defer { try? FileManager.default.removeItem(at: file) }
        let stop = Recorder()
        let work = Task { try await VoiceSound.make(of: file, amount: 0.5) { stop.add($0); while !Task.isCancelled, !stop.stopped { usleep(1_000) } } }
        while stop.values.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        work.cancel()
        try await Task.sleep(for: .milliseconds(20))
        stop.stopped = true
        await #expect(throws: RenderError.cancelled) { _ = try await work.value }
        #expect(VoiceSound.existing(of: file, amount: 0.5) == nil)

        let mute = dir.appendingPathComponent("mute.mp4")
        try RenderTestSupport.run(["-f", "lavfi", "-i", "color=c=black:s=64x64:r=30:d=1", "-c:v", "libx264", "-pix_fmt", "yuv420p", mute.path])
        #expect(try await VoiceSound.make(of: mute, amount: 0.5) == nil)
        await #expect(throws: RenderError.self) { _ = try await VoiceSound.make(of: dir.appendingPathComponent("gone.mp4"), amount: 0.5) }
    }

    @Test func triedAmountsDoNotPileUp() throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        for (n, name) in ["aa-10.caf", "aa-20.caf", "aa-30.caf", "aa-40.caf", "bb-10.caf"].enumerated() {
            let url = dir.appendingPathComponent(name)
            try Data([1]).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(n - 10) * 600)], ofItemAtPath: url.path)
        }
        VoiceSound.removeOtherAmounts(than: dir.appendingPathComponent("aa-50.caf"))
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: dir.path)) == ["aa-30.caf", "aa-40.caf", "bb-10.caf"])
    }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Double] = [], end = false
    func add(_ value: Double) { lock.withLock { list.append(value) } }
    var values: [Double] { lock.withLock { list } }
    var stopped: Bool { get { lock.withLock { end } } set { lock.withLock { end = newValue } } }
}
