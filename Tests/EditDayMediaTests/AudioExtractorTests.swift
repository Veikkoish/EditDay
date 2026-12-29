import AVFoundation
import Foundation
import Testing
@testable import EditDayMedia

private let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let simRaw = repoRoot.appendingPathComponent("refs/sim/raw.mp4")

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("editday-audio-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func runFFmpeg(_ args: [String]) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: try #require(testFFmpeg))
    p.arguments = ["-hide_banner", "-loglevel", "error", "-y"] + args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    #expect(p.terminationStatus == 0)
}

@Suite(.heavyMedia) struct AudioExtractorTests {
    @Test func wavHeaderIsCanonical() {
        let h = AudioExtractor.wavHeader(dataBytes: 32000)
        #expect(h.count == 44)
        #expect(String(decoding: h[0..<4], as: UTF8.self) == "RIFF")
        #expect(String(decoding: h[8..<12], as: UTF8.self) == "WAVE")
        #expect(String(decoding: h[36..<40], as: UTF8.self) == "data")
        #expect(h[24] == 0x80 && h[25] == 0x3E)  // 16000 little-endian
    }

    /// Words are timed from the extracted file, so its sound must sit where the video plays it.
    @Test(.enabled(if: testFFmpeg != nil), arguments: ["aac", "pcm_s16le"])
    func soundThatStartsLateKeepsItsPlace(codec: String) async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("late.mov"), out = dir.appendingPathComponent("late.wav")
        try runFFmpeg(["-f", "lavfi", "-i", "testsrc2=s=64x64:r=30:d=3", "-itsoffset", "0.7", "-f", "lavfi", "-i", "sine=440:d=1",
                       "-pix_fmt", "yuv420p", "-c:a", codec, src.path])
        let end = try await AudioExtractor.extract(from: src, to: out)
        #expect(abs(end - 1.7) < 0.03)
        let file = try AVAudioFile(forReading: out)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try #require(buffer.floatChannelData)[0]
        let first = try #require((0..<Int(buffer.frameLength)).first { abs(samples[$0]) > 0.02 })
        #expect(abs(Double(first) / 16_000 - 0.7) < 0.03)

        // Older versions left out the silence before the sound, so every word came too early. Such a file is not used again.
        let old = AudioExtractor.wavHeader(dataBytes: 32_000) + Data(count: 32_000)
        try old.write(to: out)
        #expect(abs(try await AudioExtractor.extract(from: src, to: out) - 1.7) < 0.03)
    }

    @Test(.enabled(if: testFFmpeg != nil))
    func extractsToneTo16kMono() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("tone.m4a")
        try runFFmpeg(["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=2.5",
                       "-ac", "2", "-c:a", "aac", src.path])
        let out = dir.appendingPathComponent("sub/tone.wav")

        let duration = try await AudioExtractor.extract(from: src, to: out)
        #expect(abs(duration - 2.5) < 0.05)

        let file = try AVAudioFile(forReading: out)
        #expect(file.fileFormat.sampleRate == 16000)
        #expect(file.fileFormat.channelCount == 1)
        #expect(abs(Double(file.length) / 16000 - 2.5) < 0.05)
        let attrs = try FileManager.default.attributesOfItem(atPath: out.path)
        #expect((attrs[.size] as? Int) == 44 + Int(file.length) * 2)

        // Second call reuses the newer output.
        let before = try #require(attrs[.modificationDate] as? Date)
        let again = try await AudioExtractor.extract(from: src, to: out)
        #expect(abs(again - duration) < 0.001)
        let after = try FileManager.default.attributesOfItem(atPath: out.path)[.modificationDate] as? Date
        #expect(after == before)
    }

    @Test func missingSourceIsUnreadable() async {
        let missing = URL(fileURLWithPath: "/nonexistent/editday/missing.mp4")
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("editday-missing.wav")
        await #expect(throws: MediaError.self) {
            try await AudioExtractor.extract(from: missing, to: out)
        }
    }

    /// Writes workspace/bakeoff/sim.wav for the speech bake-off (EditDaySpeechTests cannot import EditDayMedia).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EDITDAY_SLOW_TESTS"] == "1"
                   && FileManager.default.fileExists(atPath: simRaw.path)))
    func extractsSimForBakeoff() async throws {
        let out = repoRoot.appendingPathComponent("workspace/bakeoff/sim.wav")
        let duration = try await AudioExtractor.extract(from: simRaw, to: out)
        #expect(abs(duration - 115.2) < 0.2)
    }
}
