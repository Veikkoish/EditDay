import Foundation
import Testing
@testable import EditDayMedia

struct AudioAlignmentTests {
    @Test func findsBothOffsetDirectionsAcrossGainDifferences() throws {
        var seed: UInt64 = 1234567
        let reference = (0..<500).map { _ -> Double in
            seed = seed &* 6364136223846793005 &+ 1
            return Double(seed >> 40)
        }
        let recording = reference.dropFirst(37).map { 4 + 0.5 * $0 }
        #expect(try AudioAlignment.match(reference: reference, recording: recording) == 0.74)
        #expect(try AudioAlignment.match(reference: recording, recording: reference) == -0.74)
    }

    /// A recorder left running for minutes before the camera starts.
    @Test func findsAShortClipInsideALongRecording() throws {
        var seed: UInt64 = 99
        let long = (0..<30_000).map { _ -> Double in
            seed = seed &* 6364136223846793005 &+ 1
            return Double(seed >> 40)
        }
        let clip = Array(long[21_000..<21_400])
        #expect(try AudioAlignment.match(reference: clip, recording: long) == -420)
        #expect(try AudioAlignment.match(reference: long, recording: clip) == 420)
        // Ten seconds that are not in it.
        #expect(throws: AudioAlignment.Failure.self) { try AudioAlignment.match(reference: clip.reversed(), recording: long) }
    }

    @Test func rejectsSilenceAndRepeatedPatterns() {
        let silence = Array(repeating: 0.0, count: 300)
        let loop = (0..<300).map { Double($0 % 12) }
        #expect(throws: AudioAlignment.Failure.self) { try AudioAlignment.match(reference: silence, recording: silence) }
        #expect(throws: AudioAlignment.Failure.self) { try AudioAlignment.match(reference: loop, recording: loop) }
    }
}

/// Real audio through the full path: WAV files on disk, `AudioExtractor`, envelope, correlation.
struct AudioAlignmentFileTests {
    private static let rate = 16_000

    /// ~3 s of irregular tone bursts (varying length and pitch) over a faint noise floor; `lead` seconds of
    /// extra low noise are prepended, so the same event happens `lead` seconds later in the file.
    private static func samples(lead: Double, noiseSeed: UInt64) -> [Int16] {
        var seed = noiseSeed
        func noise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(Int64(bitPattern: seed) >> 33) / Double(1 << 30) - 1
        }
        let bursts: [(start: Double, length: Double, hz: Double, level: Double)] = [
            (0.20, 0.35, 440, 0.6), (0.85, 0.10, 660, 0.9), (1.10, 0.55, 330, 0.4),
            (1.95, 0.20, 880, 0.8), (2.30, 0.45, 550, 0.5),
        ]
        let total = Int((3.2 + lead) * Double(rate))
        let shift = Int(lead * Double(rate))
        return (0..<total).map { i in
            let t = Double(i - shift) / Double(rate)
            var value = 0.01 * noise()
            for b in bursts where t >= b.start && t < b.start + b.length {
                value += b.level * 0.5 * sin(2 * .pi * b.hz * t)
            }
            return Int16(max(-1, min(1, value)) * 20_000)
        }
    }

    private static func writeWAV(_ samples: [Int16], to url: URL) throws {
        var data = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + samples.count * 2)); data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        data.append(contentsOf: Array("data".utf8)); u32(UInt32(samples.count * 2))
        for s in samples { u16(UInt16(bitPattern: s)) }
        try data.write(to: url)
    }

    @Test func recoversDelayWithinOneFrameFromRealFiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("align-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let reference = dir.appendingPathComponent("reference.wav")
        let delayed = dir.appendingPathComponent("recording.wav")
        try Self.writeWAV(Self.samples(lead: 0, noiseSeed: 1), to: reference)
        try Self.writeWAV(Self.samples(lead: 0.37, noiseSeed: 2), to: delayed)
        let offset = try await AudioAlignment.offset(reference: reference, recording: delayed)
        // The recording starts 0.37 s before the shared event, so its head must be trimmed (negative offset).
        #expect(abs(offset - -0.37) <= 0.003, "offset \(offset)")
        let reverse = try await AudioAlignment.offset(reference: delayed, recording: reference)
        #expect(abs(reverse - 0.37) <= 0.003, "offset \(reverse)")
    }
}
