import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// Sound recorded as 44.1 kHz AAC, the way cameras do, is read whole every time. AVAssetReader's own conversion to 48 kHz left a hole
/// of 16 samples early in up to 8 of 100 reads: a click, found in 10 of 160 exported files.
@Suite(.heavyMedia, .enabled(if: renderHasFFmpeg)) struct SteadySoundTests {
    private static let hertz = 440.0

    private static func recording(_ dir: URL, _ name: String, rate: Int, codec: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try RenderTestSupport.run(["-f", "lavfi", "-i", "color=c=gray:s=64x64:r=30:d=4",
                                   "-f", "lavfi", "-i", "sine=frequency=\(Int(hertz)):sample_rate=\(rate):duration=4", "-c:v", "libx264", "-pix_fmt", "yuv420p",
                                   "-c:a", codec, url.path])
        return url
    }

    private static func export(_ file: URL, seconds: Double = 2) async throws -> [Float] {
        let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [.init(sourceId: "a", sourceIn: 0.5, sourceOut: 0.5 + seconds, outputStart: 0)],
                                      captions: [])
        return try await AudioPass.readFaded(try await CompositionBuilder.build(timeline: timeline, sources: ["a": file], renderID: UUID()),
                                             frames: Int(seconds * 48_000))
    }

    /// Largest step away from a sine, whose every sample follows from the two before it. Leaves out the fades at the ends.
    private static func jump(_ sound: [Float]) -> Float {
        let turn = Float(2 * cos(2 * Double.pi * hertz / 48_000))
        var most: Float = 0
        for i in 300..<sound.count - 300 {
            let expected = turn * sound[i - 1] - sound[i - 2]
            most = max(most, abs(sound[i] - expected))
        }
        return most
    }

    private func worst(of count: Int, _ read: @escaping @Sendable () async throws -> [Float]) async throws -> (jump: Float, broken: Int) {
        try await withThrowingTaskGroup(of: Float.self) { group in
            for _ in 0..<count { group.addTask { Self.jump(try await read()) } }
            return try await group.reduce((0, 0)) { (max($0.0, $1), $0.1 + ($1 > 0.01 ? 1 : 0)) }
        }
    }

    @Test func noReadHasAHole() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try Self.recording(dir, "phone.mp4", rate: 44_100, codec: "aac")
        let exported = try await worst(of: 240) { try await Self.export(file) }
        #expect(exported.broken == 0, "\(exported) of 240 exports")
        // What extracted and enhanced sound is made from: here from the start of the file and from its middle.
        for first in [0, 62_400] {
            let read = try await worst(of: 400) {
                // Opened each time: it hardly ever happened with a file that was read before.
                let sound = try await SoundReader.open(file)
                let part = try await BlockingIO.run { (flag) throws(MediaError) in try sound.read(first: first, frames: 24_000, flag: flag) }
                // The coder needs a moment to begin.
                return Array(part.dropFirst(1_500))
            }
            #expect(read.broken == 0, "\(read) of 400 reads from \(first)")
        }
    }

    /// Played backwards the hole would be near the end.
    @Test func noReversedSoundHasAHole() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try Self.recording(dir, "phone.mp4", rate: 44_100, codec: "aac")
        let made = try await worst(of: 200) {
            let out = dir.appendingPathComponent(UUID().uuidString + ".wav")
            try await MediaReverser.audio(file, range: 1.3...1.8, usable: 0...4, to: out)
            return try await AudioFileReader.readFloat(url: out).samples
        }
        #expect(made.broken == 0, "\(made) of 200 files")
    }

    /// Converting must not move the sound against the picture, nor make it longer.
    @Test(arguments: [44_100, 32_000, 22_050]) func theSoundStaysInPlace(rate: Int) async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        func place(_ sound: [Float]) -> Double {
            var (a, b) = (0.0, 0.0)
            for i in 480..<sound.count - 480 {
                let angle = 2 * Double.pi * Self.hertz * Double(i) / 48_000
                let value = Double(sound[i])
                a += value * sin(angle)
                b += value * cos(angle)
            }
            return atan2(b, a) / (2 * Double.pi * Self.hertz) * 48_000
        }
        // Without compression and at 48 kHz nothing is converted at all.
        let exact = try Self.recording(dir, "exact.mov", rate: 48_000, codec: "pcm_s16le"), file = try Self.recording(dir, "phone.mp4", rate: rate, codec: "aac")
        let wanted = place(try await Self.export(exact)), exported = place(try await Self.export(file))
        #expect(abs(exported - wanted) < 1, "\(exported) \(wanted)")
        func whole(_ url: URL) async throws -> [Float] {
            let sound = try await SoundReader.open(url)
            #expect(abs(sound.duration - 4) < 0.05)
            return try await BlockingIO.run { (flag) throws(MediaError) in try sound.read(first: 24_000, frames: 96_000, flag: flag) }
        }
        let read = place(try await whole(file)), other = place(try await whole(exact))
        #expect(abs(read - other) < 1, "\(read) \(other)")
    }
}
