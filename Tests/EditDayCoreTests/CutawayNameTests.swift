import Foundation
import Testing
@testable import EditDayCore

@Suite struct CutawayNameTests {
    @Test func projectsWithoutNamesRoundTripUnchanged() throws {
        let old = #"{"id":"c1","start":{"t":1},"end":{"t":2},"placement":"full","kind":"photo","asset":"assets/photo/a.png"}"#
        var clip = try JSONDecoder().decode(Cutaway.self, from: Data(old.utf8))
        #expect(clip.name == nil && clip.title == "a.png")
        #expect(!String(decoding: try JSONEncoder().encode(clip), as: UTF8.self).contains("name"))
        clip.name = "Coil circles"
        let again = try JSONDecoder().decode(Cutaway.self, from: JSONEncoder().encode(clip))
        #expect(again == clip && again.title == "Coil circles" && again.extras.isEmpty)
    }

    @Test func titlesAndLanes() {
        var clip = Cutaway(id: "c1", start: .t(0), end: .t(1), kind: .motion, params: ["html": "assets/motion/src/coils.html"])
        #expect(clip.title == "coils")
        clip.params = ["template": "text-card", "values": ["text": "Hello"]]
        #expect(clip.title == "Hello")
        #expect(Cutaway.cleanName(" a\nb ") == "a b" && Cutaway.cleanName(" \n") == nil)
        #expect(Cutaway.lane(named: "g2") == 1 && Cutaway.lane(named: "V2") == -1 && Cutaway.lane(named: "-2") == -2)
        #expect(Cutaway.lane(named: "V1") == nil && Cutaway.lane(named: "G3") == nil && Cutaway.lane(named: "x") == nil)
        #expect(Cutaway.laneName(1) == "G2" && Cutaway.laneName(-1) == "V2")
    }
}
