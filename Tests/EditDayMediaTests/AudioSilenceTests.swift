import Foundation
import Testing
@testable import EditDayMedia

@Suite("Audio Silence")
struct AudioSilenceTests {
    /// Writes a 16 kHz mono s16le WAV (canonical 44-byte header, as AudioExtractor writes).
    static func writeWAV(_ samples: [Float], sampleRate: Int = 16_000) throws -> URL {
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        let bytes = samples.count * 2
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(sampleRate); u32(sampleRate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        for s in samples {
            let v = Int16(max(-32768, min(32767, (s * 32767).rounded())))
            withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("silence-\(UUID().uuidString).wav")
        try d.write(to: url)
        return url
    }

    @Test func findsGapBetweenTones() throws {
        let rate = 16_000.0
        // tone 0–2.0 s, silence (low noise floor) 2.0–3.15 s, tone 3.15–5.0 s, quiet 0.1 s pause at 4.0 s.
        var x = dspSine(frequency: 300, amplitudeDB: -12, seconds: 5, sampleRate: rate)
        var seed: UInt64 = 42
        for i in Int(2.0 * rate)..<Int(3.15 * rate) {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            x[i] = Float(Int64(bitPattern: seed >> 11) % 1000) / 1000 * 0.0005
        }
        for i in Int(4.0 * rate)..<Int(4.1 * rate) { x[i] = 0 }
        let url = try Self.writeWAV(x)
        defer { try? FileManager.default.removeItem(at: url) }
        let ranges = try SilenceDetector.detect(wav: url)
        #expect(ranges.count == 1, "\(ranges)")
        let gap = try #require(ranges.first)
        #expect(abs(gap.lowerBound - 2.0) <= 0.03, "\(gap)")
        #expect(abs(gap.upperBound - 3.15) <= 0.03, "\(gap)")
    }

    @Test func allSilentFileIsOneRange() throws {
        let url = try Self.writeWAV([Float](repeating: 0, count: 16_000))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try SilenceDetector.detect(wav: url) == [0...1])
    }

    @Test func garbageThrows() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID().uuidString).wav")
        try Data("not a wav".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: AudioDSPError.self) { try SilenceDetector.detect(wav: url) }
    }
}
