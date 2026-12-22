import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

struct BlendFinderTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("editday-finder-\(UUID().uuidString)", isDirectory: true)

    /// Writes empty files `days` old.
    private func finder(_ files: [String: Double], recent: [String] = []) throws -> BlendFinder {
        let fm = FileManager.default, desk = root.appendingPathComponent("Desktop", isDirectory: true)
        for (path, days) in files {
            let url = desk.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: url.path)
        }
        let list = root.appendingPathComponent("recent-files.txt")
        try recent.map { $0.hasPrefix("/") ? $0 : desk.appendingPathComponent($0).path }.joined(separator: "\n").write(to: list, atomically: true, encoding: .utf8)
        return BlendFinder(roots: [desk], recentLists: [list])
    }

    private func names(_ search: BlendSearch) -> [String] { search.matches.map { URL(fileURLWithPath: $0.path).lastPathComponent } }

    @Test func ranksTheRightFileAndSkipsMaterialsAndBackups() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let finder = try finder([
            "Hey Mac/hardware/mac.blend": 60, "Hey Mac/hardware/Assets/materials/x/mac-chrome.blend": 1, "Hey Mac/hardware/assets/Models/hey-mac.blend": 1,
            "Hey Mac/hardware/mac.blend1": 60, "Archive/Hey Mac old/mac.blend": 300, "Lamp/lamp.blend": 3,
        ], recent: ["Hey Mac/hardware/mac.blend", "/gone/hey mac.blend"])
        let found = finder.find("Hey Mac")
        #expect(names(found) == ["mac.blend", "mac.blend"] && !found.close)
        #expect(found.matches[0].why == ["opened recently"] && found.matches[1].why == ["archived"])
        #expect(finder.find("toaster").matches.isEmpty)
        #expect(names(finder.find("")).first == "mac.blend" && finder.find("").matches.count == 3)
    }

    @Test func twoCopiesOfAProductAreCloseUntilTheProjectUsesOne() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let finder = try finder(["Omni/Mechanical/omniframe.blend": 30, "Omni/Blender/omniframe6.blend": 200], recent: ["Omni/Mechanical/omniframe.blend"])
        let first = finder.find("omniframe")
        #expect(names(first) == ["omniframe.blend", "omniframe6.blend"] && first.close)
        let six = URL(fileURLWithPath: first.matches[1].path)
        let known = finder.find("omniframe", used: [six])
        #expect(names(known).first == "omniframe6.blend" && !known.close && known.matches[0].why.contains("used by this project"))
    }
}
