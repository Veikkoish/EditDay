import Foundation
import Testing
@testable import EditDayCore

@Suite struct ClipTransitionTests {
    /// Three clips of one recording that follow each other: 2 s, 1 s, 3 s.
    static func project(_ change: (inout [Cut]) -> Void = { _ in }) -> Project {
        var p = Project(id: "p", title: "p", sources: [Source(id: "a", mediaId: "a", path: "a.mov", duration: 30)])
        p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2), Cut(id: "c2", source: "a", in: 4, out: 5), Cut(id: "c3", source: "a", in: 8, out: 11)]
        p.cuts[1].transition = ClipTransition(.dissolve)
        p.cuts[2].transition = ClipTransition(.dip, seconds: 0.6, color: "#FFFFFF")
        change(&p.cuts)
        return p
    }
    static func kinds(_ p: Project) -> [String: TransitionKind] {
        Dictionary(uniqueKeysWithValues: p.cuts.compactMap { c in c.transition.map { (c.id, $0.kind) } })
    }

    // MARK: Data

    @Test func oldAndNewerProjectsRoundTrip() throws {
        func json(_ data: Data) throws -> [String: JSONValue] { try JSONDecoder().decode([String: JSONValue].self, from: data) }
        let old = Data(#"{"id":"k1","source":"a","in":0,"out":4,"later":7}"#.utf8)
        let cut = try JSONDecoder().decode(Cut.self, from: old)
        #expect(cut.transition == nil)
        #expect(try json(JSONEncoder().encode(cut)) == json(old), "saved as it was")

        let newer = Data(#"{"id":"k1","source":"a","in":0,"out":4,"transition":{"kind":"spiral","seconds":0.7,"turns":3,"direction":"inward","color":"red"}}"#.utf8)
        let strange = try JSONDecoder().decode(Cut.self, from: newer)
        #expect(strange.transition?.kind == .unknown("spiral") && strange.transition?.way == .left)
        #expect(try json(JSONEncoder().encode(strange)) == json(newer), "nothing of a newer version is lost")
        #expect(Self.project { $0[1].transition = strange.transition }.clipJoins[1].plain == .unknownKind)

        let short = try JSONDecoder().decode(ClipTransition.self, from: Data(#"{"kind":"whip"}"#.utf8))
        #expect(short == ClipTransition(.whip) && short.seconds == 0.4)
        #expect(ClipTransition(.dip, color: "#FF8000").rgb == (1, 128.0 / 255, 0) && ClipTransition(.dip, color: "red").rgb == (0, 0, 0))
    }

    // MARK: What is drawn

    @Test func theLengthIsWhatFits() {
        func drawn(_ change: (inout [Cut]) -> Void) -> [Double] { Self.project(change).clipJoins.map { ($0.seconds * 1000).rounded() / 1000 } }
        #expect(drawn { _ in } == [0, 0.5, 0.6])
        #expect(drawn { $0[1].transition?.seconds = 9 } == [0, 1.4, 0.6], "at most 2 s, and the 1 s clip needs 0.3 s for the other one")
        #expect(drawn { $0[1].transition?.seconds = 2; $0[2].transition?.seconds = 2 } == [0, 1, 1], "two long ones share the clip")
        #expect(drawn { $0[2].transition = nil; $0[1].transition?.seconds = 2; $0[1].out = 4.2 } == [0, 0.4, 0])
        #expect(drawn { $0[1].speed = 4 } == [0, 0.25, 0.25], "output time counts, not footage")
        #expect(drawn { $0[1].transition?.seconds = 0.04; $0[2].transition?.seconds = -1 } == [0, 0, 0])
        #expect(drawn { $0[2].outputStart = 3.5 } == [0, 0.5, 0], "not over a gap")
        #expect(drawn { $0[2].outputStart = 3 + 1e-9 } == [0, 0.5, 0.6])
        #expect(drawn { $0[0].transition = ClipTransition(.slide) } == [0, 0.5, 0.6], "nothing comes before the first clip")
        #expect(drawn { $0[0].hidden = true; $0[1].hidden = true } == [0, 0, 0.6])
        let why = Self.project { $0[0].transition = ClipTransition(); $0[1].transition?.seconds = 0.01; $0[2].outputStart = 9 }.clipJoins
        #expect(why.map(\.plain) == [.first, .tooShort, .gap] && why.map(\.from) == [nil, "c1", "c2"])
        #expect(TimelineBuilder.build(project: Self.project(), words: nil, captions: nil, style: .default).joins == Self.project().clipJoins)
    }

    @Test(arguments: TransitionKind.known) func motionIsCalm(_ kind: TransitionKind) {
        let looks = (0...200).map { TransitionLook(kind, at: Double($0) / 200) }
        func share(_ look: TransitionLook) -> Double { max(look.mix, look.shift) }
        #expect(share(looks[0]) == 0 && share(looks[200]) == 1 && looks[0].cover == 0 && looks[200].cover == 0)
        #expect(looks[0].zoom == 1 && looks[200].zoom == 1 && looks[0].blur == 0 && looks[200].blur == 0)
        for (a, b) in zip(looks, looks.dropFirst()) {
            #expect(share(b) >= share(a), "never back")
            if kind != .dip { #expect(share(b) - share(a) < 0.03, "never a jump") }
            #expect(abs(b.cover - a.cover) < 0.03 && abs(b.zoom - a.zoom) < 0.01 && abs(b.blur - a.blur) < 0.01)
        }
        #expect(looks.allSatisfy { (0...1).contains($0.mix) && (0...1).contains($0.shift) && (0...1).contains($0.cover) && (1...1.25).contains($0.zoom) })
        #expect(kind != .dip || looks[100].cover == 1)
        #expect(TransitionLook(kind, at: -3) == looks[0] && TransitionLook(kind, at: 7) == looks[200])
    }

    // MARK: Edits

    @Test func splittingKeepsItOnTheFirstPiece() throws {
        var p = Self.project()
        _ = try PrecisionPicture.apply(.split(.picture("c2"), 75), project: &p)
        #expect(p.cuts.count == 4 && p.cuts[2].id == "c4")
        #expect(Self.kinds(p) == ["c2": .dissolve, "c3": .dip])
        // Joined again it is as before, and a transition set on the split goes with the cut.
        p.cuts[2].transition = ClipTransition(.whip)
        _ = try PrecisionPicture.apply(.joinPictures(["c2", "c4"]), project: &p)
        #expect(p.cuts == Self.project().cuts)
    }

    @Test func deletingTrimmingAndSpeedKeepTheRest() throws {
        var p = Self.project()
        _ = try PrecisionPicture.apply(.delete(.picture("c2")), project: &p)
        #expect(Self.kinds(p) == ["c3": .dip] && p.clipJoins[1].from == "c1", "it still leads into its clip, now from c1")
        _ = try PrecisionPicture.apply(.delete(.picture("c1")), project: &p)
        #expect(p.clipJoins.map(\.plain) == [.first] && Self.kinds(p) == ["c3": .dip], "kept, not drawn")

        p = Self.project()
        _ = try PrecisionPicture.apply(.trim(.picture("c2"), .end, 66), project: &p, ripple: .everything)
        #expect(Self.kinds(p) == ["c2": .dissolve, "c3": .dip])
        #expect(p.clipJoins.map { ($0.seconds * 1000).rounded() } == [0, 200, 200], "0.2 s left, shared")
        p = Self.project()
        _ = ClipSpeedEditing.setSpeed(2, ids: ["c2"], project: &p)
        #expect(Self.kinds(p) == ["c2": .dissolve, "c3": .dip])
        let turned = ReverseClip.mirror(p.cuts[1], source: "r", end: 7)
        #expect(turned.transition == p.cuts[1].transition)
    }

    @Test func movingTakesItAlong() throws {
        var p = Self.project()
        let timeline = TimelineBuilder.build(project: p, words: nil, captions: nil, style: .default)
        try PrecisionPicture.move("c2", frame: 200, project: &p, timeline: timeline)
        #expect(p.cuts.map(\.id) == ["c1", "c3", "c2"] && Self.kinds(p) == ["c2": .dissolve, "c3": .dip])
        #expect(p.clipJoins.map(\.plain) == [.first, .gap, .gap], "gaps on both sides now")
    }

    @Test func cuttingAndInsertingMakePlainJoins() throws {
        #expect(CutEditor.removeOutputRange(0.5...0.8, cuts: Self.project().cuts).map { $0.transition?.kind } == [nil, nil, .dissolve, .dip])
        #expect(CutEditor.removeOutputRange(1.9...2.2, cuts: Self.project().cuts).map { $0.transition?.kind } == [nil, .dissolve, .dip],
                "the beginning of c2 went, the clip still has its transition")
        #expect(CutEditor.subtract(8.5...9, from: Self.project().cuts, sourceId: "a").map { $0.transition?.kind } == [nil, .dissolve, .dip, nil])
        var p = Self.project()
        try PrecisionPicture.insert(Source(id: "b", mediaId: "b", path: "b.mov", duration: 1), into: &p, at: 4)
        #expect(p.cuts.map { $0.transition?.kind } == [nil, .dissolve, .dip, nil, nil])
        // Everything between c1 and c2 comes back: no cut is left there, so no transition either.
        let whole = CutEditor.insert(2...4, into: Self.project().cuts, sourceId: "a")
        #expect(whole.map(\.id) == ["c1", "c3"] && whole.map { $0.transition?.kind } == [nil, .dip])
        #expect(CutEditor.insert(6...6.5, into: Self.project().cuts, sourceId: "a").map { $0.transition?.kind } == [nil, .dissolve, nil, .dip])
    }

    @Test func roughCuts() {
        var p = Self.project()
        TimelineRoughcut.apply([.init(start: 0.5, end: 0.8, reason: .silence), .init(start: 2, end: 2.3, reason: .retake)], to: &p)
        #expect(p.cuts.map { $0.transition?.kind } == [nil, nil, .dissolve, .dip], "a rough cut of the timeline keeps them")
        PrecisionPicture.replaceCuts(&p, with: [Cut(id: "c1", source: "a", in: 0, out: 5), Cut(id: "c2", source: "a", in: 6, out: 9)], duration: 30)
        #expect(Self.kinds(p).isEmpty, "a new cut list starts with plain cuts")
    }

    @Test func changingAndRemoving() {
        var p = Self.project { $0[2].outputStart = 5 }
        #expect(p.changeTransitions(into: nil) { TransitionChange(kind: .slide, direction: .up).applied(to: $0) } == 2)
        #expect(p.cuts[1].transition == ClipTransition(.slide, direction: .up) && p.cuts[0].transition == nil)
        #expect(p.changeTransitions(into: ["c1"]) { _ in ClipTransition() } == 0, "nothing comes before c1")
        #expect(p.changeTransitions(into: nil) { _ in nil } == 2 && Self.kinds(p).isEmpty)
        // A length that was never chosen follows the kind; a chosen one stays.
        #expect(TransitionChange(kind: .whip).applied(to: ClipTransition(.dissolve)).seconds == 0.4)
        #expect(TransitionChange(kind: .whip).applied(to: ClipTransition(.dissolve, seconds: 0.9)).seconds == 0.9)
        #expect(TransitionChange(color: "#000000").applied(to: ClipTransition(.dip, color: "#FFFFFF")).color == nil)
        #expect(TransitionChange(seconds: 1).applied(to: nil) == ClipTransition(.dissolve, seconds: 1))
    }
}
