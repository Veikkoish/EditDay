import Foundation
import Testing
@testable import EditDayCore

/// `hidden` came later: older projects must open and be saved as they were.
@Suite struct HiddenFieldTests {
    @Test func projectsFromBeforeHidingRoundTrip() throws {
        let cut = Data(#"{"id":"k1","source":"a","in":0,"out":4,"later":7}"#.utf8)
        let cutaway = Data(#"{"id":"c1","start":{"word":1},"end":{"word":2},"placement":"full","kind":"photo","asset":"assets/p.png"}"#.utf8)
        func json(_ data: Data) throws -> [String: JSONValue] { try JSONDecoder().decode([String: JSONValue].self, from: data) }

        var oldCut = try JSONDecoder().decode(Cut.self, from: cut)
        #expect(oldCut.hidden == nil)
        let sameCut = try json(JSONEncoder().encode(oldCut))
        #expect(sameCut["hidden"] == nil && sameCut["later"]?.doubleValue == 7)
        oldCut.hidden = true
        #expect(try JSONDecoder().decode(Cut.self, from: JSONEncoder().encode(oldCut)) == oldCut)

        var oldCutaway = try JSONDecoder().decode(Cutaway.self, from: cutaway)
        #expect(oldCutaway.hidden == nil)
        #expect(try json(JSONEncoder().encode(oldCutaway))["hidden"] == nil)
        oldCutaway.hidden = true
        #expect(try json(JSONEncoder().encode(oldCutaway))["hidden"] == .bool(true))
        #expect(try JSONDecoder().decode(Cutaway.self, from: JSONEncoder().encode(oldCutaway)) == oldCutaway)

        let captions = Data(#"{"mode":"auto","overrides":[],"manual":[{"text":"Hi","start":1,"end":2}]}"#.utf8)
        var old = try JSONDecoder().decode(Captions.self, from: captions)
        #expect(old.manual.map(\.hidden) == [nil])
        #expect(try json(JSONEncoder().encode(old))["manual"]?.arrayValue?.first?.objectValue?["hidden"] == nil)
        old.manual[0].hidden = true
        #expect(try json(JSONEncoder().encode(old))["manual"]?.arrayValue?.first?.objectValue?["hidden"] == .bool(true))
        #expect(try JSONDecoder().decode(Captions.self, from: JSONEncoder().encode(old)) == old)
    }
}
