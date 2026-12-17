import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct MotionGCTests {
    let f: SessionFixture
    let fm = FileManager.default
    var folder: URL { f.dir.appendingPathComponent("assets/motion", isDirectory: true) }

    init() throws {
        f = try SessionFixture()
        try fm.createDirectory(at: folder.appendingPathComponent("src"), withIntermediateDirectories: true)
    }

    @discardableResult
    func file(_ name: String, bytes: Int = 10, age: TimeInterval = 3600) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(repeating: 1, count: bytes).write(to: url)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    func reference(_ name: String) throws {
        try f.store.mutate(command: "ref") { p in
            p.cutaways = [Cutaway(id: "m", start: .word(0), end: .word(2), kind: .motion, asset: "assets/motion/\(name)")]
            return "ref"
        }
    }

    @Test func removesOnlyUnreferencedFilesAndTheirSidecars() throws {
        let kept = try file("aaaaaaaaaaaa.mov")
        let orphan = try file("bbbbbbbbbbbb.mov")
        let sidecar = AssetSource.sidecarURL(for: orphan)
        try Data("{}".utf8).write(to: sidecar)
        let bespoke = try file("src/page.mov")
        try reference("aaaaaaaaaaaa.mov")
        let dry = try MotionGC.gc(projectDir: f.dir, dryRun: true)
        #expect(dry.removed == ["assets/motion/bbbbbbbbbbbb.mov"] && fm.fileExists(atPath: orphan.path))
        let real = try MotionGC.gc(projectDir: f.dir, dryRun: false)
        #expect(real.removed == dry.removed && real.bytes == 10)
        #expect(!fm.fileExists(atPath: orphan.path) && !fm.fileExists(atPath: sidecar.path))
        #expect(fm.fileExists(atPath: kept.path) && fm.fileExists(atPath: bespoke.path))
    }

    @Test func historyProtectsForTwentyVersions() throws {
        let url = try file("cccccccccccc.mov")
        try reference("cccccccccccc.mov")
        try f.store.mutate(command: "drop") { p in
            p.cutaways = []
            return "drop"
        }
        #expect(try MotionGC.gc(projectDir: f.dir, dryRun: false).removed.isEmpty)
        for i in 0..<20 {
            try f.store.mutate(command: "noise") { p in
                p.title = "t\(i)"
                return "noise"
            }
        }
        #expect(try MotionGC.gc(projectDir: f.dir, dryRun: false).removed == ["assets/motion/cccccccccccc.mov"])
        #expect(!fm.fileExists(atPath: url.path))
    }

    @Test func undecodableSnapshotStillProtects() throws {
        try file("dddddddddddd.mov")
        try Data("not json dddddddddddd.mov".utf8).write(to: f.store.historyDir.appendingPathComponent("9999-broken.json"))
        #expect(try MotionGC.gc(projectDir: f.dir, dryRun: false).removed.isEmpty)
    }

    @Test func freshFilesAreLeftAlone() throws {
        try file("eeeeeeeeeeee.mov", age: 5)
        #expect(try MotionGC.gc(projectDir: f.dir, dryRun: false).removed.isEmpty)
    }

    @Test func symlinksAreNeverTouched() throws {
        let outside = f.sb.root.appendingPathComponent("precious.mov")
        try Data("keep".utf8).write(to: outside)
        let link = folder.appendingPathComponent("ffffffffffff.mov")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(try MotionGC.gc(projectDir: f.dir, dryRun: false, now: Date().addingTimeInterval(9999)).removed.isEmpty)
        #expect(fm.fileExists(atPath: outside.path))
        #expect((try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil)
    }

    @Test func folderLinkedOutsideTheProjectIsNeverTouched() throws {
        try fm.removeItem(at: folder)
        let outside = f.sb.root.appendingPathComponent("elsewhere", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: outside.appendingPathComponent("111111111111.mov"))
        try fm.createSymbolicLink(at: folder, withDestinationURL: outside)
        #expect(try MotionGC.gc(projectDir: f.dir, dryRun: false, now: Date().addingTimeInterval(9999)).removed.isEmpty)
        #expect(fm.fileExists(atPath: outside.appendingPathComponent("111111111111.mov").path))
        #expect(throws: PipelineError.self) { try MotionPipeline.prepareFolder(projectDir: f.dir) }
    }

    @Test func autoGCDeletesOldestFirstUntilUnderTheLimit() throws {
        try file("222222222222.mov", bytes: 100, age: 9000)
        try file("333333333333.mov", bytes: 100, age: 7000)
        try file("444444444444.mov", bytes: 100, age: 5000)
        try reference("222222222222.mov")
        #expect(try MotionGC.autoGC(projectDir: f.dir, limit: 1000).removed.isEmpty)
        #expect(try MotionGC.autoGC(projectDir: f.dir, limit: 250).removed == ["assets/motion/333333333333.mov"])
    }
}
