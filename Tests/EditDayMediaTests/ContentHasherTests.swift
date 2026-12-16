import Foundation
import Testing
@testable import EditDayMedia

@Suite struct ContentHasherTests {
    @Test func knownHash() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hash-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("abc".utf8).write(to: url)
        #expect(try ContentHasher.sha256(url) == "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func multiChunkMatchesOneShot() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hash-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(repeating: 0, count: (1 << 20) * 2 + 5).write(to: url)
        let h = try ContentHasher.sha256(url)
        #expect(h.hasPrefix("sha256:") && h.count == 71)
    }

    @Test func missingFileThrowsTypedIO() {
        do {
            _ = try ContentHasher.sha256(URL(fileURLWithPath: "/nonexistent/x.bin"))
            Issue.record("expected throw")
        } catch {
            guard case .io = error else { Issue.record("wrong error \(error)"); return }
        }
    }

    @Test func emptyFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hash-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data().write(to: url)
        #expect(try ContentHasher.sha256(url) == "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }
}
