import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

@Suite struct LeftoverFilesTests {
    private static let id = "41EADA87-C69C-4343-9EA8-8FB8A4CDCD1A"

    private func project(_ files: [String: TimeInterval]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leftover-\(UUID().uuidString)")
        for (name, age) in files {
            let url = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
        }
        return dir
    }

    @Test func halfMadeFilesGo() throws {
        let names = ["renders/.export-\(Self.id).mp4", "renders/.export-\(Self.id).mp4.sb-3bd2bcc7-ppo0mx",
                     "assets/motion/.e54eb30d2229.partial-\(Self.id).mov", "assets/audio/.\(Self.id).wav",
                     "derived/audio/.timeline-\(Self.id).wav", "derived/audio/.a.wav.\(Self.id).part", "media/reversed/.\(Self.id).mov"]
        let dir = try project(Dictionary(uniqueKeysWithValues: names.map { ($0, 7200) }))
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(LeftoverFiles.sweep(projectDir: dir) == names.sorted())
        #expect(LeftoverFiles.sweep(projectDir: dir).isEmpty)
    }

    @Test func everythingElseStays() throws {
        let dir = try project([
            "renders/video-v3.mp4": 1e6, "renders/.DS_Store": 1e6, "renders/.my-draft.mp4": 1e6, "renders/export-\(Self.id).mp4": 1e6,
            "assets/audio/\(Self.id).wav": 1e6, "assets/\(".\(Self.id).wav")": 1e6,
            // Still being written: one of its two files is new.
            "renders/.export-\(Self.id).mp4": 7200, "renders/.export-\(Self.id).mp4.sb-1-a": 5,
        ])
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(LeftoverFiles.sweep(projectDir: dir).isEmpty)
    }

    /// An export that was asleep with the Mac for an hour still has its file open.
    @Test func aFileInUseStays() throws {
        let name = "renders/.export-\(Self.id).mp4", dir = try project([name: 7200])
        defer { try? FileManager.default.removeItem(at: dir) }
        let open = try FileHandle(forUpdating: dir.appendingPathComponent(name))
        #expect(LeftoverFiles.sweep(projectDir: dir).isEmpty)
        try open.close()
        #expect(LeftoverFiles.sweep(projectDir: dir) == [name])
    }

    /// While its program opened and closed other files, a file in use was sometimes taken for left over, and deleted.
    @Test func aFileInUseIsSeenWhileOthersComeAndGo() async throws {
        let dir = try project(["a.mp4": 0]), file = dir.appendingPathComponent("a.mp4"), other = dir.appendingPathComponent("b")
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("y".utf8).write(to: other)
        let handle = try FileHandle(forUpdating: file)
        let busy = Mutex(true)
        let threads = (0..<4).map { _ in
            Thread {
                while busy.withLock({ $0 }) {
                    let files = (0..<40).map { _ in open(other.path, O_RDONLY) }
                    for fd in files where fd >= 0 { close(fd) }
                }
            }
        }
        for thread in threads { thread.start() }
        let missed = (0..<150).filter { _ in !OpenFiles.contains(file) }.count
        busy.withLock { $0 = false }
        #expect(missed == 0)
        try handle.close()
        #expect(!OpenFiles.contains(file) && !OpenFiles.contains(dir.appendingPathComponent("none")))
    }

    @Test func linkedFoldersAreNotTouched() throws {
        let other = try project(["real/.export-\(Self.id).mp4": 7200]), dir = try project(["project.json": 0])
        defer { for d in [other, dir] { try? FileManager.default.removeItem(at: d) } }
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("renders"), withDestinationURL: other.appendingPathComponent("real"))
        #expect(LeftoverFiles.sweep(projectDir: dir).isEmpty)
    }
}
