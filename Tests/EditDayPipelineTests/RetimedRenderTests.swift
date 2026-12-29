import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// Exports an edit of sped-up, reversed and split clips, and reads back which source frame each output frame shows and when each
/// beep sounds. The footage carries its own frame number as nine black or white stripes, and a beep each second.
@Suite(.heavyMedia) struct RetimedRenderTests {
    /// Linked sound: the camera's own, or a separate recording that started 0.25 s after the camera.
    @Test(.enabled(if: hasFFmpeg), arguments: [false, true])
    func everyFrameAndBeepIsWhereTheEditPutsIt(recording: Bool) async throws {
        let f = try SessionFixture()
        defer { withExtendedLifetime(f) {} }
        let video = f.dir.appendingPathComponent("media/a.mp4")
        // Beeps at 0.2, 1.2, … s.
        let beep = "0.6*sin(2*PI*1000*t)*lt(abs(mod(t+0.3,1)-0.5),0.03)"
        try Self.ffmpeg(["-f", "lavfi", "-i", "color=black:s=270x480:r=30:d=8,format=gray,geq=lum='255*mod(floor(N/pow(2,floor(X/30))),2)'",
                         "-f", "lavfi", "-i", "aevalsrc='\(beep)':s=48000:d=8", "-shortest", "-pix_fmt", "yuv420p", "-crf", "12",
                         "-c:a", "aac", video.path])
        if recording {
            try FileManager.default.createDirectory(at: f.dir.appendingPathComponent("assets/audio"), withIntermediateDirectories: true)
            try Self.ffmpeg(["-ss", "0.25", "-i", video.path, "-vn", "-c:a", "pcm_s16le", f.dir.appendingPathComponent("assets/audio/mic.wav").path])
        }
        try FileManager.default.removeItem(at: f.dir.appendingPathComponent(TranscriptFiles.wordsFile))
        try f.store.mutate(command: "test") { p in
            p.sources[0].duration = 8
            // c1 starts half a source frame in: at double speed every output frame would otherwise fall exactly between two source
            // frames, and either one is right.
            let half = 0.5 / 30
            p.cuts = [Cut(id: "c1", source: "a", in: 0.5 + half, out: 2.5 + half, outputStart: 0), Cut(id: "c2", source: "a", in: 3, out: 5, outputStart: 2),
                      Cut(id: "c3", source: "a", in: 5, out: 7, outputStart: 5)]
            p.cutaways = [(5.3, "k1", 1.0), (6.4, "k2", 2.0)].map { start, id, from in
                var c = Cutaway(id: id, start: .t(start), end: .t(start + 0.5), kind: .video, asset: "media/a.mp4", params: .object(["in": .number(from)]))
                c.manualRange = start...(start + 0.5)
                c.lane = -1
                return c
            }
            if recording {
                var mix = p.audioMix ?? ProjectAudio()
                mix.camera.muted = true
                mix.tracks = [ProjectAudioTrack(id: UUID(), name: "mic", asset: "assets/audio/mic.wav", referenceSource: "a", offset: 0.25)]
                p.audioMix = mix
            }
            return "setup"
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        _ = try await session.setCutSpeed(ids: ["c1"], speed: 2, expected: EditBase(await session.snapshot))
        _ = try await session.reverseClips([.picture("c2"), .graphic("k2")])
        _ = try await session.applyPrecision(.split(.picture("c3"), 135), base: EditBase(await session.snapshot))
        let out = f.dir.appendingPathComponent("out.mp4")
        _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: out, projectDir: f.dir)

        // c1 at double speed 0–1 s, c2 backwards 1–3 s, nothing 3–4 s, c3 4–6 s under k1 (4.3–4.8) and the backwards k2 (5.4–5.9).
        func expected(_ n: Int) -> Int {
            switch n {
            case ..<30: 15 + 2 * n
            case ..<90: 149 - (n - 30)
            case ..<120: 0
            case 129..<144: 30 + n - 129
            case 162..<177: 74 - (n - 162)
            default: 150 + n - 120
            }
        }
        let shown = try Self.frameNumbers(out)
        #expect(shown.count == 180)
        let wrong = shown.enumerated().filter { $1 != expected($0) }.map { "\($0): \($1), not \(expected($0))" }
        #expect(wrong.isEmpty, "\(wrong.count) frames: \(wrong.prefix(12).joined(separator: "; "))")

        // Source 1.2 and 2.2 at double speed; 4.2 and 3.2 backwards; 5.2 and 6.2 forward.
        let beeps = try Self.beeps(out), wanted = [0.35, 0.85, 1.8, 2.8, 4.2, 5.2]
        let onTime = beeps.count == wanted.count && zip(beeps, wanted).allSatisfy { abs($0 - $1) < 0.02 }
        #expect(onTime, "\(beeps)")
    }

    static func ffmpeg(_ arguments: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: try #require(ffmpegPath))
        p.arguments = ["-y", "-v", "error"] + arguments
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }

    private static func frameNumbers(_ video: URL) throws -> [Int] {
        let raw = video.appendingPathExtension("gray")
        try ffmpeg(["-i", video.path, "-an", "-vf", "scale=90:160,format=gray", "-fps_mode", "passthrough", "-f", "rawvideo", raw.path])
        let data = [UInt8](try Data(contentsOf: raw)), size = 90 * 160
        return (0..<data.count / size).map { n in
            (0..<9).reduce(0) { $0 + (data[n * size + 80 * 90 + $1 * 10 + 5] > 127 ? 1 << $1 : 0) }
        }
    }

    /// Middle of each stretch of sound.
    private static func beeps(_ video: URL) throws -> [Double] {
        let raw = video.appendingPathExtension("f32")
        try ffmpeg(["-i", video.path, "-vn", "-ac", "1", "-ar", "8000", "-f", "f32le", raw.path])
        let samples = try Data(contentsOf: raw).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let loud = samples.indices.filter { abs(samples[$0]) > 0.15 }
        var out: [(Int, Int)] = []
        for i in loud { if let last = out.last, i - last.1 < 800 { out[out.count - 1].1 = i } else { out.append((i, i)) } }
        return out.map { Double($0.0 + $0.1) / 16_000 }
    }
}
