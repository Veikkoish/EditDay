@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import EditDayMedia

@Suite struct AudioStitcherTests {
    private static func writeTone(seconds: Double, to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let frames = AVAudioFrameCount(seconds * 48_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let data = buffer.floatChannelData![0]
        for i in 0..<Int(frames) { data[i] = Float(sin(Double(i) * 2 * .pi * 440 / 48_000) * 0.3) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    @Test func joinsPiecesWithSilentGapIntoOneFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "stitch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appending(path: "a.caf"), b = dir.appending(path: "b.caf"), out = dir.appending(path: "out.m4a")
        try Self.writeTone(seconds: 2, to: a)
        try Self.writeTone(seconds: 1, to: b)
        // a plays 10–11 (its second half is cut), b 11.5–12.5: 2.5 s with a 0.5 s gap.
        try await AudioStitcher.stitch([
            AudioStitchPiece(file: b, sourceStart: 0, start: 11.5, duration: 1),
            AudioStitchPiece(file: a, sourceStart: 0, start: 10, duration: 1),
        ], to: out)
        let info = try await MediaProbe.probe(out)
        #expect(info.hasAudio)
        #expect(abs(info.duration - 2.5) < 0.1, "duration \(info.duration)")
    }
}
