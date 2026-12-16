import Foundation
import Testing
@testable import EditDayServices

@Suite struct LocalMediaStoreTests {
    let root: URL
    let project: URL
    let src: URL
    let store = LocalMediaStore()

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("t2-\(UUID().uuidString)")
        project = root.appendingPathComponent("proj")
        let srcDir = root.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        src = srcDir.appendingPathComponent("raw.mp4")
        try Data("one".utf8).write(to: src)
    }

    private func cleanup() { try? FileManager.default.removeItem(at: root) }

    @Test func symlinksByDefault() throws {
        defer { cleanup() }
        let rel = try store.importMedia(src, intoProject: project, copy: false)
        #expect(rel == "media/raw.mp4")
        let dest = project.appendingPathComponent(rel)
        let target = try FileManager.default.destinationOfSymbolicLink(atPath: dest.path)
        #expect(target.hasPrefix("/"))
        #expect(try Data(contentsOf: dest) == Data("one".utf8))
    }

    @Test func copies() throws {
        defer { cleanup() }
        let rel = try store.importMedia(src, intoProject: project, copy: true)
        let dest = project.appendingPathComponent(rel)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: dest.path)) == nil)
        #expect(try Data(contentsOf: dest) == Data("one".utf8))
    }

    @Test func reusesSameSource() throws {
        defer { cleanup() }
        let a = try store.importMedia(src, intoProject: project, copy: false)
        let b = try store.importMedia(src, intoProject: project, copy: false)
        #expect(a == b)
        // An existing symlink to the same source is reused even when copy is requested.
        #expect(try store.importMedia(src, intoProject: project, copy: true) == a)
        let p2 = root.appendingPathComponent("proj2")
        let c = try store.importMedia(src, intoProject: p2, copy: true)
        #expect(try store.importMedia(src, intoProject: p2, copy: true) == c)
    }

    @Test func suffixesOnClash() throws {
        defer { cleanup() }
        let other = root.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let o1 = other.appendingPathComponent("raw.mp4"); try Data("two".utf8).write(to: o1)
        let other2 = root.appendingPathComponent("other2")
        try FileManager.default.createDirectory(at: other2, withIntermediateDirectories: true)
        let o2 = other2.appendingPathComponent("raw.mp4"); try Data("three".utf8).write(to: o2)
        #expect(try store.importMedia(src, intoProject: project, copy: false) == "media/raw.mp4")
        #expect(try store.importMedia(o1, intoProject: project, copy: false) == "media/raw-2.mp4")
        #expect(try store.importMedia(o2, intoProject: project, copy: false) == "media/raw-3.mp4")
        #expect(try store.importMedia(o1, intoProject: project, copy: false) == "media/raw-2.mp4")
    }

    @Test func missingSource() {
        defer { cleanup() }
        #expect(throws: MediaStoreError.sourceMissing(path: "/nope/x.mp4")) {
            try store.importMedia(URL(fileURLWithPath: "/nope/x.mp4"), intoProject: project, copy: false)
        }
    }

    @Test func transcodeStubThrows() async {
        await #expect(throws: TranscodeError.notImplemented) {
            try await LocalTranscodeService().transcode(src, to: src, preset: "proxy")
        }
    }
}
