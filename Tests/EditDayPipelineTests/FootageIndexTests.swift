import EditDayCore
import EditDayEval
import Foundation
import Testing
@testable import EditDayPipeline

private func sample(_ t: Double, _ words: [String], hash: String = "0f0f0f0f0f0f0f0f") -> FootageIndexFile.Sample {
    FootageIndexFile.Sample(t: t, dhash: hash, crops: nil, words: words)
}

private let index = FootageIndexFile(entries: [
    .init(path: "/f/blender arm.mp4", size: 1, mtime: 1, duration: 10,
          samples: [sample(0.5, ["modeling"]), sample(1.5, ["modeling"]), sample(2.5, ["sculpting", "render"], hash: "f0f0f0f0f0f0f0f0")]),
    .init(path: "/f/xcode.mp4", size: 1, mtime: 1, duration: 5, samples: [sample(0.5, ["swift", "build"], hash: "3333333333333333")]),
])

@Test func footageSearchRanksAndMergesHits() {
    let hits = FootageSearcher(index: index).search("modeling", limit: 5)
    #expect(hits == [BrollHit(path: "/f/blender arm.mp4", start: 0, end: 2, score: 1)])
    #expect(FootageSearcher(index: index).search("nothinghere", limit: 5).isEmpty)
    #expect(FootageSearcher(index: index).search("", limit: 5).isEmpty)
}

@Test func footageSearchMatchesFileNameAtLowerWeight() {
    let hits = FootageSearcher(index: index).search("xcode", limit: 5)
    #expect(hits.map(\.path) == ["/f/xcode.mp4"])
    #expect(hits.first?.score == 0.6)
}

@Test func footageIndexRoundTripsThroughProtocol() async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("editday-footage-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    let store = FootageIndex(paths: EditDayPaths(home: home, userHome: home))
    #expect(try await store.search("swift", limit: 3).isEmpty)
    try store.save(index)
    #expect(try store.load() == index)
    let search: any FootageSearching = store
    #expect(try await search.search("swift", limit: 3).map(\.path) == ["/f/xcode.mp4"])
}

@Test func footageUpdatePrunesDeletedFilesAndSkipsUnreadableOnes() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("editday-footage-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let dir = root.appendingPathComponent("clips")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("not a video".utf8).write(to: dir.appendingPathComponent("broken.mp4"))
    let store = FootageIndex(paths: EditDayPaths(home: root.appendingPathComponent("home"), userHome: root))
    let gone = dir.resolvingSymlinksInPath().appendingPathComponent("gone.mp4").path
    try store.save(FootageIndexFile(entries: index.entries + [.init(path: gone, size: 1, mtime: 1, duration: 1, samples: [])]))
    let summary = try await store.update(dir: dir)
    #expect(summary.files == 1 && summary.indexed == 0 && summary.failed.count == 1 && summary.removed == 1)
    #expect(try store.load().entries == index.entries)
    await #expect(throws: FootageIndexError.self) { try await store.update(dir: root.appendingPathComponent("missing")) }
}

@Test func brollScoringUsesHashThenSearch() {
    let near: UInt64 = 0x3333_3333_3333_3331
    let far: UInt64 = 0xcccc_cccc_cccc_cccc
    let r = Eval.scoreBroll(edit: "e.mov", index: index, frames: 5, nonFace: [
        (near, ["swift", "build"]), (near, []), (far, ["swift"]), (0, ["swift"]),
    ], maxDistance: 2)
    #expect(r.nonFaceSeconds == 4 && r.matchedSeconds == 2)
    #expect(r.queries == 1 && r.hitsAt3 == 1 && r.skippedNoText == 1)
}

@Test func footageSaveIsThrottled() {
    #expect(!FootageIndex.shouldSave(unsaved: 0, secondsSinceSave: 999))
    #expect(!FootageIndex.shouldSave(unsaved: 9, secondsSinceSave: 29))
    #expect(FootageIndex.shouldSave(unsaved: 10, secondsSinceSave: 0))
    #expect(FootageIndex.shouldSave(unsaved: 1, secondsSinceSave: 30))
}

@Test func brollReportDoesNotIndex() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("editday-footage-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let paths = EditDayPaths(home: root.appendingPathComponent("home"), userHome: root)
    var notes: [String] = []
    let report = try await Eval(paths: paths).brollReport(edit: root.appendingPathComponent("none.mov"), footage: root, notes: &notes)
    #expect(report == nil && notes == ["run eday broll index --dir \(root.path)"])
    #expect(!fm.fileExists(atPath: FootageIndex(paths: paths).file.path))
}
