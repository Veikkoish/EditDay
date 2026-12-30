import Foundation
import Testing
@testable import EditDayCore

@Suite struct OverlayAnimationTests {
    static let card = NormalizedRect(x: 0.1, y: 0.6, width: 0.8, height: 0.2)

    static func look(_ kind: OverlayAnimationKind, _ time: Double, duration: Double = 2, seconds: Double = 0.4, way: TransitionDirection? = nil,
                     resting: NormalizedRect = card) -> OverlayLook {
        let a = OverlayAnimation(kind, seconds: seconds, direction: way)
        return OverlayMotion(in: a, out: a).look(at: time, duration: duration, resting: resting)
    }

    static func overlay(_ id: String = "g", _ range: ClosedRange<Double> = 1...3) -> Cutaway {
        var c = Cutaway(id: id, start: .t(range.lowerBound), end: .t(range.upperBound), kind: .photo, asset: "a.png")
        c.manualRange = range
        return c
    }

    @Test(arguments: OverlayAnimationKind.moving) func startsAndEndsAwayAndRestsExactly(_ kind: OverlayAnimationKind) {
        for time in [0.4, 0.40001, 1, 1.6] { #expect(Self.look(kind, time) == .rest) }
        // Media times are rounded to 1/30,000 s.
        #expect(Self.look(kind, 0.4 - 1.0 / 30_000) == .rest && Self.look(kind, 1.6 + 1.0 / 30_000) == .rest)
        for time in [0.0, 2] {
            let look = Self.look(kind, time)
            switch kind {
            case .slide: #expect(abs(look.y - 0.4) < 1e-12 && look.x == 0 && look.scale == 1, "just below the canvas")
            case .pop: #expect(look.opacity == 0 && abs(look.scale - 0.8) < 1e-12)
            case .scale: #expect(look.scale == 0)
            case .type, .unknown: break
            }
        }
        // Out is in, backwards.
        for t in stride(from: 0.02, to: 0.4, by: 0.03) {
            let a = Self.look(kind, t), b = Self.look(kind, 2 - t)
            #expect(abs(a.y - b.y) < 1e-9 && abs(a.scale - b.scale) < 1e-9 && abs(a.opacity - b.opacity) < 1e-9)
        }
    }

    /// Typing is drawn by the text's own page: the overlay does not move. It may take longer, and shares the clip like the others.
    @Test func typingLeavesTheOverlayWhereItIs() throws {
        let type = OverlayAnimation(.type)
        #expect(type.seconds == 1.5 && type.isDrawn && type.kind.range.upperBound == 8)
        let motion = OverlayMotion(in: OverlayAnimation(.type, seconds: 5), out: OverlayAnimation(.pop, seconds: 1))
        #expect(motion.seconds(duration: 10) == (5, 1) && abs(motion.seconds(duration: 3).in - 2.5) < 1e-9)
        for time in [0.0, 1, 4] { #expect(motion.look(at: time, duration: 10, resting: Self.card) == .rest) }
        let json = try JSONEncoder().encode(type)
        #expect(try JSONDecoder().decode(OverlayAnimation.self, from: json) == type && OverlayAnimationKind(rawValue: "type") == .type)
        // Too long for a movement.
        #expect(OverlayAnimationChange(kind: .slide).applied(to: OverlayAnimation(.type, seconds: 5)).seconds == 2)
        #expect(OverlayAnimationChange(kind: .slide).applied(to: type).seconds == 0.4)
    }

    @Test func calm() {
        let steps = stride(from: 0.0, through: 0.4, by: 0.001)
        #expect(steps.map { Self.look(.scale, $0).scale }.allSatisfy { $0 <= 1 })
        let pop = steps.map { Self.look(.pop, $0).scale }, top = pop.max() ?? 0
        #expect(top > 1.015 && top < 1.021)
        // One small overshoot, no bounce: up, then down to rest.
        let moves: [Double] = zip(pop, pop.dropFirst()).map { $1 - $0 }
        #expect(zip(moves, moves.dropFirst()).filter { $0 * $1 < 0 }.count == 1)
        let slide = steps.map { Self.look(.slide, $0).y }
        #expect(zip(slide, slide.dropFirst()).allSatisfy { $0 >= $1 } && slide.allSatisfy { $0 >= 0 })
    }

    @Test func slidesFromJustOutsideTheCanvas() {
        func start(_ way: TransitionDirection) -> OverlayLook { Self.look(.slide, 0, way: way) }
        func end(_ way: TransitionDirection) -> OverlayLook { Self.look(.slide, 2, way: way) }
        func near(_ a: OverlayLook, _ x: Double, _ y: Double) -> Bool { abs(a.x - x) < 1e-9 && abs(a.y - y) < 1e-9 }
        #expect(near(start(.left), 0.9, 0) && near(end(.left), -0.9, 0))
        #expect(near(start(.right), -0.9, 0) && near(end(.right), 0.9, 0))
        #expect(near(start(.up), 0, 0.4) && near(end(.up), 0, -0.8))
        #expect(near(start(.down), 0, -0.8) && near(end(.down), 0, 0.4))
        // Already outside: nothing to come from.
        #expect(near(Self.look(.slide, 0, way: .up, resting: NormalizedRect(x: 0, y: 1.2, width: 1, height: 1)), 0, 0))
    }

    @Test func shortClipsShareTheirTime() {
        let motion = OverlayMotion(in: OverlayAnimation(.pop, seconds: 1), out: OverlayAnimation(.pop, seconds: 0.5))
        #expect(motion.seconds(duration: 3) == (1, 0.5))
        let short = motion.seconds(duration: 0.75)
        #expect(abs(short.in - 0.5) < 1e-9 && abs(short.out - 0.25) < 1e-9)
        #expect(motion.look(at: 0.5, duration: 0.75, resting: .full) == .rest)
        for duration in [0, -1, .nan, .infinity] { #expect(motion.seconds(duration: duration) == (0, 0)) }
        #expect(motion.look(at: .nan, duration: 1, resting: .full) == .rest)
        // Impossible lengths from a file.
        for seconds in [0, -1, Double.nan] { #expect(!OverlayAnimation(.pop, seconds: seconds).isDrawn) }
        #expect(OverlayMotion(in: OverlayAnimation(.pop, seconds: 1e308), out: OverlayAnimation(.pop, seconds: 1e308)).seconds(duration: 1) == (0.5, 0.5))
    }

    @Test func oldAndUnknownRoundTrip() throws {
        let old = #"{"id":"c1","start":{"t":0},"end":{"t":1},"placement":"full","kind":"photo","asset":"a.png","fades":{"fadeIn":0.2,"fadeOut":0}}"#
        let plain = try JSONDecoder().decode(Cutaway.self, from: Data(old.utf8))
        #expect(plain.animateIn == nil && plain.animateOut == nil)
        let written = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? NSDictionary)
        #expect(written == (try JSONSerialization.jsonObject(with: Data(old.utf8)) as? NSDictionary))

        let newer = #"{"id":"c1","start":{"t":0},"end":{"t":1},"placement":"full","kind":"photo","asset":"a.png","#
            + #""animateIn":{"kind":"swirl","seconds":0.7,"turns":3},"animateOut":{"kind":"slide","seconds":0.5,"direction":"diagonal"}}"#
        let c = try JSONDecoder().decode(Cutaway.self, from: Data(newer.utf8))
        #expect(c.animateIn?.kind == .unknown("swirl") && c.animateIn?.extras["turns"] == .number(3))
        #expect(c.animateOut?.way(.out) == .down)
        let kept = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(c)) as? NSDictionary)
        #expect(kept == (try JSONSerialization.jsonObject(with: Data(newer.utf8)) as? NSDictionary))
        // Drawn as none.
        let shown = TimelineBuilder.mapCutaways([c], words: nil, map: TimelineMap(cuts: [Cut(id: "a", source: "s", in: 0, out: 5)]), talentSourceId: "s", format: .vertical1080).kept
        #expect(shown.first?.animateIn == nil && shown.first?.animateOut?.kind == .slide)
    }

    @Test func changesKeepWhatWasChosen() {
        let first = OverlayAnimationChange(kind: .slide, direction: .left).applied(to: nil)
        #expect(first == OverlayAnimation(.slide, seconds: 0.4, direction: .left))
        #expect(OverlayAnimationChange(kind: .pop).applied(to: first) == OverlayAnimation(.pop, seconds: 0.3))
        #expect(OverlayAnimationChange(kind: .pop).applied(to: OverlayAnimation(.slide, seconds: 1)) == OverlayAnimation(.pop, seconds: 1))
        #expect(OverlayAnimationChange(seconds: 0.8).applied(to: first) == OverlayAnimation(.slide, seconds: 0.8, direction: .left))
    }

    private static func project(_ c: Cutaway) -> (Project, RenderTimeline) {
        var p = TimelineBuilderTests.project(cuts: [Cut(id: "c", source: "a", in: 0, out: 10)])
        p.cutaways = [c]
        return (p, TimelineBuilder.build(project: p, words: nil, captions: [], style: .default))
    }

    @Test func splitTrimAndMove() throws {
        var c = Self.overlay()
        (c.animateIn, c.animateOut) = (OverlayAnimation(.slide), OverlayAnimation(.pop))
        func edited(_ edit: PrecisionEdit) throws -> [Cutaway] {
            var (p, t) = Self.project(c)
            try PrecisionOverlay.apply(edit, project: &p, timeline: t)
            return p.cutaways
        }
        let halves = try edited(.split(.graphic("g"), 60))
        #expect(halves.map(\.animateIn) == [c.animateIn, nil] && halves.map(\.animateOut) == [nil, c.animateOut])
        for edit in [PrecisionEdit.trim(.graphic("g"), .start, 45), .trim(.graphic("g"), .end, 70), .moveGraphic("g", startFrame: 150, lane: 1)] {
            let all = try edited(edit)
            #expect(all.count == 1 && all[0].animateIn == c.animateIn && all[0].animateOut == c.animateOut)
        }
    }

    @Test func checksUseTheRestingPlace() {
        var c = Self.overlay()
        c.transform = OverlayTransform(x: 0.1, y: 0.1, scale: 0.5)
        let plain = Self.project(c).1.cutaways[0]
        (c.animateIn, c.animateOut) = (OverlayAnimation(.slide), OverlayAnimation(.scale))
        let moving = Self.project(c).1.cutaways[0]
        #expect(moving.animateIn != nil)
        for time in [1.0, 1.1, 2, 2.95] {
            #expect(moving.visibleFootprint(atOutput: time) == plain.visibleFootprint(atOutput: time) && moving.visibleFootprint(atOutput: time) != nil)
        }
    }
}
