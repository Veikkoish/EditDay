import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

struct DesktopBasicsTests {
    @Test func savedCaptionDefaultIsUsedForNewProjects() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = EditDayPaths(home: root.appendingPathComponent("home"), userHome: root)
        var style = CaptionStyle.default
        style.font = "Helvetica Neue"
        style.size = 0.065
        style.color = "#FFE600"
        style.box = true
        let saved = try JSONDecoder().decode(CaptionDefault.self,
            from: JSONEncoder().encode(CaptionDefault(preset: "outline", style: style)))
        let made = try NewProject(paths: paths).run(name: "Custom", projectsDir: root, captionDefault: saved)
        let inputs = try RenderInputs.load(projectDir: URL(fileURLWithPath: made.path))
        #expect(inputs.project.style == "outline")
        #expect(inputs.style.font == style.font && inputs.style.size == style.size)
        #expect(inputs.style.color == style.color && inputs.style.box == style.box)
    }

    @Test func newProjectStyleIsValidatedAndSaved() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = EditDayPaths(home: root.appendingPathComponent("home"), userHome: root)
        let creator = NewProject(paths: paths)
        let made = try creator.run(name: "Styled", projectsDir: root, style: "outline")
        let loaded = try ProjectStore(directory: URL(fileURLWithPath: made.path)).load()
        #expect(loaded.style == "outline")
        #expect(throws: PipelineError.self) { try creator.run(name: "Invalid", projectsDir: root, style: "missing-style") }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("invalid").path))
    }

    @Test func cacheCleanupKeepsAdjacentProjectMediaAndSymlinkTargets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = EditDayPaths(home: root, userHome: root)
        try FileManager.default.createDirectory(at: paths.cacheDir, withIntermediateDirectories: true)
        let media = root.appendingPathComponent("user-media")
        try Data("keep".utf8).write(to: media)
        try Data(repeating: 1, count: 100).write(to: paths.cacheDir.appendingPathComponent("cached"))
        try FileManager.default.createSymbolicLink(at: paths.cacheDir.appendingPathComponent("link"), withDestinationURL: media)
        let cache = CacheMaintenance(paths: paths)
        #expect(cache.bytes() == 100)
        try cache.clear()
        #expect(cache.bytes() == 0)
        #expect(try Data(contentsOf: media) == Data("keep".utf8))
    }
}
