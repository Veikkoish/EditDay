import Foundation
import Testing
@testable import EditDayMedia

/// refs/sim/raw.mp4 relative to this file (Tests/EditDayMediaTests/ -> repo root).
private let simPath = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("refs/sim/raw.mp4").path

@Suite struct MediaProbeTests {
    @Test func probesRotatedFixture() async throws {
        let url = try #require(Bundle.module.url(forResource: "rotated", withExtension: "mp4", subdirectory: "Fixtures"))
        let info = try await MediaProbe.probe(url)
        #expect(info.rotation == -90)
        #expect(info.codedSize == .init(width: 64, height: 36))
        #expect(info.displaySize == .init(width: 36, height: 64))
        #expect(info.hasVideo)
        #expect(info.hasAudio)
        #expect(info.audioChannels == 1)
        #expect(info.audioSampleRate == 44100)
        #expect(abs(info.duration - 1.0) < 0.1)
        #expect(abs((info.fps ?? 0) - 30) < 0.5)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: simPath)))
    func probesSimRaw() async throws {
        let info = try await MediaProbe.probe(URL(fileURLWithPath: simPath))
        #expect(info.rotation == -90)
        #expect(info.displaySize == .init(width: 1080, height: 1920))
        #expect(abs(info.duration - 115.2) < 0.5)
        #expect(abs((info.fps ?? 0) - 30) < 0.5)
    }

    @Test func missingFileThrowsUnreadable() async {
        let url = URL(fileURLWithPath: "/nonexistent/nope.mp4")
        do {
            _ = try await MediaProbe.probe(url)
            Issue.record("expected throw")
        } catch {
            guard case .unreadable = error else { Issue.record("wrong error \(error)"); return }
        }
    }

    @Test func mirroredDetection() {
        #expect(!MediaProbe.isMirrored(.identity))
        #expect(!MediaProbe.isMirrored(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)))
        #expect(MediaProbe.isMirrored(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 0, ty: 0)))
        #expect(MediaProbe.isMirrored(CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)))
    }

    @Test func rotationNormalization() {
        #expect(MediaProbe.rotationDegrees(.identity) == 0)
        #expect(MediaProbe.rotationDegrees(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)) == -90)
        #expect(MediaProbe.rotationDegrees(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)) == 90)
        #expect(MediaProbe.rotationDegrees(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)) == 180)
    }

    @Test(arguments: [("cut.mp4", "not copied completely"), ("clip", "must end in .mp4")])
    func filesThatDoNotOpenSayWhy(name: String, wanted: String) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + name)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("not a video".utf8).write(to: file)
        await #expect { _ = try await MediaProbe.probe(file) } throws: { String(describing: $0).contains(wanted) }
    }
}
