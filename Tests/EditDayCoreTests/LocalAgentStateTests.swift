import Foundation
import Testing
@testable import EditDayCore

struct LocalAgentStateTests {
    @Test func outputRemovalSplitsAcrossSourcesAndKeepsIDsUnique() {
        let cuts = [Cut(id: "c1", source: "a", in: 10, out: 12), Cut(id: "c2", source: "b", in: 20, out: 23)]
        let result = CutEditor.removeOutputRange(1...3, cuts: cuts)
        #expect(result.map(\.source) == ["a", "b"])
        #expect(result.map(\.in) == [10, 21] && result.map(\.out) == [11, 23])
        let split = CutEditor.removeOutputRange(0.5...1, cuts: cuts)
        #expect(split.count == 3 && Set(split.map(\.id)).count == 3)
        #expect(TimelineMap(cuts: split).duration == 4.5)
    }

    @Test func expiredAgentAndPreviousCompletionCannotHideCurrentActivity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = AgentActivity(tool: "cut_words")
        try first.save(directory: dir)
        #expect(AgentActivity.load(directory: dir)?.id == first.id)
        #expect(AgentActivity.load(directory: dir, now: first.expires.addingTimeInterval(1)) == nil)
        let second = AgentActivity(tool: "export")
        try second.save(directory: dir)
        first.clear(directory: dir)
        #expect(AgentActivity.load(directory: dir)?.id == second.id)
        second.clear(directory: dir)
        #expect(AgentActivity.load(directory: dir) == nil)
    }
}
