import Foundation
import Testing
@testable import EditDayCore

@Suite struct TodoListTests {
    @Test func linesAreAddedAndTheUsersOwnStay() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("todo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let list = TodoList(paths: EditDayPaths(home: home, userHome: home))
        let day = try Date("2026-12-23T12:00:00Z", strategy: .iso8601)
        #expect(try list.open().isEmpty)
        #expect(try list.add("Blur a face\n  that moves", date: day))
        #expect(try list.open() == ["2026-12-23 Blur a face that moves"])
        #expect(try !list.add("blur a face that moves"), "once is enough")
        // Edited by hand: a line of their own, one ticked, no line break at the end.
        var text = try String(contentsOf: list.file, encoding: .utf8)
        text = text.replacingOccurrences(of: "- [ ]", with: "- [x]") + "- [ ] my own line"
        try Data(text.utf8).write(to: list.file)
        #expect(try list.add("Blur a face that moves", date: day), "it was done, and is wanted again")
        #expect(try list.open() == ["my own line", "2026-12-23 Blur a face that moves"])
        #expect(try String(contentsOf: list.file, encoding: .utf8).hasPrefix(text))
        #expect(throws: StoreError.self) { try list.add(" \n ") }
    }
}
