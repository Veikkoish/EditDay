import Foundation
import Testing
@testable import EditDayCore

@Suite struct PanelArrangementTests {
    @Test func colorsReplacesTextAndClosingItBringsTextBack() {
        var p = PanelArrangement()
        p.toggle(.colors)
        #expect(p.open == [.colors, .sources])
        p.toggle(.colors)
        #expect(p.open == [.text, .sources])
    }

    @Test func goingBackToTextIsNotAStepToUndo() {
        var p = PanelArrangement()
        p.toggle(.colors); p.toggle(.text)
        #expect(p.open == [.text, .sources])
        p.toggle(.text)
        #expect(p.open == [.sources])
    }

    @Test func aFreeSlotIsUsedBeforeAnythingIsReplaced() {
        var p = PanelArrangement()
        p.toggle(.sources)
        p.toggle(.colors)
        #expect(p.leading == .text && p.trailing == .colors)
        p.toggle(.sources)
        #expect(p.leading == .text && p.trailing == .sources)
    }

    @Test func theLastPanelStaysAndPanelsTradePlaces() {
        var p = PanelArrangement(leading: .colors, trailing: nil)
        p.toggle(.colors)
        #expect(p.open == [.colors])
        p = PanelArrangement()
        p.show(.colors, in: .trailing)
        #expect(p.open == [.text, .colors])
        p.show(.colors, in: .leading)
        #expect(p.leading == .colors && p.trailing == .text)
        p.show(.text); p.show(.text, in: .trailing)
        #expect(p.leading == .colors && p.trailing == .text)
    }

    @Test func survivesSaving() throws {
        var p = PanelArrangement()
        p.toggle(.colors)
        var q = try JSONDecoder().decode(PanelArrangement.self, from: JSONEncoder().encode(p))
        #expect(q == p)
        q.toggle(.colors)
        #expect(q.open == [.text, .sources])
    }
}
