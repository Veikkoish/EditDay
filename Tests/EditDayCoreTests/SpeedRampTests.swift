import Foundation
import Testing
@testable import EditDayCore

@Suite struct SpeedRampTests {
    static func ramp(_ points: (Double, Double)...) -> SpeedRamp { SpeedRamp(points.map { .init(time: $0.0, speed: $0.1) }) }
    /// 0–4 s and 5–9 s of a 10 s recording; the first slows to a half in the middle.
    static func project(_ change: (inout Project) -> Void = { _ in }) -> Project {
        FreezeFrameTests.project { p in
            p.cuts[0].ramp = SpeedRampPreset.slowMiddle.ramp(from: 0, to: 4)
            change(&p)
        }
    }
    private func map(_ p: Project) -> TimelineMap { TimelineMap(cuts: TimelineBuilder.effectiveCuts(p)) }

    // MARK: Data

    @Test func roundTripAndWhatIsNotPlayed() throws {
        func json(_ data: Data) throws -> [String: JSONValue] { try JSONDecoder().decode([String: JSONValue].self, from: data) }
        let old = Data(#"{"id":"k1","source":"a","in":0,"out":4,"speed":2}"#.utf8)
        let plain = try JSONDecoder().decode(Cut.self, from: old)
        #expect(plain.ramp == nil && plain.pace == Pace(speed: 2))
        #expect(try json(JSONEncoder().encode(plain)) == json(old))
        let new = Data(#"{"id":"k1","source":"a","in":0,"out":4,"ramp":{"points":[{"time":1,"speed":1},{"time":2,"speed":0.5}],"shape":"later"}}"#.utf8)
        let cut = try JSONDecoder().decode(Cut.self, from: new)
        #expect(cut.pace.ramp != nil)
        #expect(try json(JSONEncoder().encode(cut)) == json(new))
        // Nonsense stays in the file and plays at the clip's speed.
        for bad in [#"[]"#, #"[{"time":1,"speed":0}]"#, #"[{"time":1,"speed":99}]"#, #"[{"time":1,"speed":1},{"time":1,"speed":2}]"#] {
            let text = Data("{\"id\":\"k1\",\"source\":\"a\",\"in\":0,\"out\":4,\"ramp\":{\"points\":\(bad)}}".utf8)
            let odd = try JSONDecoder().decode(Cut.self, from: text)
            #expect(odd.pace == .normal)
            #expect(try json(JSONEncoder().encode(odd)) == json(text))
        }
        var still = cut
        still.freeze = 1
        #expect(still.pace == .normal)
    }

    // MARK: The map

    private static func randomPace(_ r: inout SplitMix) -> Pace {
        var at = Double.random(in: 0...3, using: &r)
        let points = (0..<Int.random(in: 1...6, using: &r)).map { _ in
            at += .random(in: 0.05...4, using: &r)
            return SpeedRamp.Point(time: at, speed: .random(in: SpeedRamp.speeds, using: &r))
        }
        return Pace(speed: [1, 0.5, 1.7, 6].randomElement(using: &r) ?? 1, ramp: SpeedRamp(points))
    }

    @Test func invertibleMonotonicAndTheSameInParts() {
        var r = SplitMix(state: 11)
        for _ in 0..<300 {
            let pace = Self.randomPace(&r), from = Double.random(in: 0...6, using: &r), to = from + .random(in: 0.1...20, using: &r)
            let whole = pace.length(from: from, to: to)
            var last = -1.0
            for i in 0...50 {
                let o = whole * Double(i) / 50, s = pace.source(from: from, after: o)
                #expect(abs(pace.length(from: from, to: s) - o) < 1e-9, "there and back")
                #expect(s > last)
                last = s
            }
            #expect(abs(last - to) < 1e-9)
            // Divided anywhere, also many times, it lasts as long.
            var parts = 0.0, at = from
            for _ in 0..<20 { let next = min(to, at + .random(in: 0...1.5, using: &r)); parts += pace.length(from: at, to: next); at = next }
            parts += pace.length(from: at, to: to)
            #expect(abs(parts - whole) < 1e-9)
            #expect(pace.length(from: to, to: from) == -whole)
            let edges = pace.edges(from: from, to: to)
            #expect(edges.first == from && edges.last == to && zip(edges, edges.dropFirst()).allSatisfy { $0 < $1 })
            // Straight between its edges, which is what the render relies on.
            for (a, b) in zip(edges, edges.dropFirst()) {
                #expect(abs(pace.length(from: a, to: (a + b) / 2) - pace.length(from: a, to: b) / 2) < 1e-9)
            }
        }
    }

    /// The stretches are close to the smooth curve they stand for: 2 ms at most, for the steepest preset.
    @Test func shortStretchesFollowTheCurve() throws {
        for preset in SpeedRampPreset.allCases {
            let pace = Pace(ramp: preset.ramp(from: 0, to: 6)), ramp = try #require(pace.ramp)
            var smooth = 0.0, worst = 0.0
            for i in 0..<60_000 {
                let s = Double(i) / 10_000
                smooth += 1 / ramp.speed(at: s + 0.00005) / 10_000
                worst = max(worst, abs(pace.length(from: 0, to: s + 0.0001) - smooth))
            }
            #expect(worst < 0.002, "\(preset): \(worst)")
            #expect(abs(pace.rate(at: 3) - (preset == .slowMiddle ? 0.5 : preset == .fastMiddle ? 2 : ramp.speed(at: 3))) < 0.02)
        }
        #expect(SpeedRampPreset.easeIn.ramp(from: 0, to: 0.3) == nil)
    }

    @Test func withoutARampNothingIsCalculatedDifferently() {
        var r = SplitMix(state: 3)
        for _ in 0..<500 {
            let speed = Double.random(in: 0.5...20, using: &r), a = Double.random(in: 0...50, using: &r), b = Double.random(in: 0...50, using: &r)
            #expect(Pace(speed: speed).length(from: a, to: b) == (b - a) / speed && Pace(speed: speed).source(from: a, after: b) == a + b * speed)
            #expect(Pace(speed: speed, ramp: Self.ramp((1, 1), (2, 1))) == Pace(speed: speed))
        }
    }

    // MARK: Edits

    @Test func laterThingsMoveWithTheirFootage() throws {
        var p = Self.project { $0.cuts[0].ramp = nil }
        var over = Cutaway(id: "k", start: .t(2), end: .t(3), kind: .photo, asset: "p.png")
        over.manualRange = 5...6
        p.cutaways = [over]
        p.captions.manual = [.init(text: "yo", start: 2, end: 3)]
        #expect(ClipSpeedEditing.setRamp(ids: ["a"], project: &p) { SpeedRampPreset.slowMiddle.ramp(from: $0.in, to: $0.out) } == 1)
        let pace = p.cuts[0].pace, length = pace.length(from: 0, to: 4)
        #expect(length > 5 && length < 6.5 && abs(map(p).duration - length - 4) < 1e-9)
        #expect(abs((p.cutaways[0].manualRange?.lowerBound ?? 0) - (length + 1)) < 1e-9)
        #expect(abs(p.captions.manual[0].start - pace.length(from: 0, to: 2)) < 1e-9 && abs(p.captions.manual[0].end - pace.length(from: 0, to: 3)) < 1e-9)
        // Twice as fast is half as long, ramp and all; without it everything is where it was.
        #expect(ClipSpeedEditing.setSpeed(2, ids: ["a"], project: &p) == 1)
        #expect(abs(map(p).entries[0].duration - length / 2) < 1e-9)
        #expect(ClipSpeedEditing.setSpeed(1, ids: ["a"], project: &p) == 1 && ClipSpeedEditing.setRamp(ids: ["a"], project: &p) { _ in nil } == 1)
        #expect(map(p).duration == 8 && abs(p.captions.manual[0].start - 2) < 1e-9 && abs((p.cutaways[0].manualRange?.lowerBound ?? 0) - 5) < 1e-9)
    }

    @Test func wordsAndCaptionsFollow() throws {
        let p = Self.project(), pace = p.cuts[0].pace
        let timeline = TimelineBuilder.build(project: p, words: TimelineBuilderTests.words(18), captions: nil, style: .default)
        let starts = timeline.captions.flatMap { $0.tokens ?? [] }
        #expect(starts.count >= 8)
        for i in 0..<8 {
            #expect(starts.contains { $0.text == "w\(i)" && abs($0.start - pace.length(from: 0, to: Double(i) * 0.5)) < 1e-6 }, "w\(i): \(starts)")
        }
    }

    @Test(arguments: [PrecisionRipple.everything, .standard]) func splitsAndTrimsAtAFrame(_ mode: PrecisionRipple) throws {
        var p = Self.project()
        let whole = map(p), n = Int(whole.entries[0].duration * 30) / 2
        let shown = whole.entries[0].source(atOutput: Double(n) / 30)
        _ = try PrecisionPicture.apply(.split(.picture("a"), n), project: &p, ripple: mode)
        #expect(p.cuts.count == 3 && p.cuts[0].ramp == p.cuts[1].ramp && abs(p.cuts[1].in - shown) < 1e-9)
        #expect(abs(map(p).duration - whole.duration) < 1e-9)
        for t in stride(from: 0.0, to: whole.entries[0].duration, by: 0.07) {
            let e = try #require(map(p).entries.last { $0.outputStart <= t + 1e-9 })
            #expect(abs(e.source(atOutput: t) - whole.entries[0].source(atOutput: t)) < 1e-9, "every moment is where it was")
        }
        _ = try PrecisionPicture.apply(.joinPictures(["a", p.cuts[1].id]), project: &p)
        #expect(p.cuts.count == 2 && abs(map(p).duration - whole.duration) < 1e-9)
        // The end goes to a frame, and back out again.
        _ = try PrecisionPicture.apply(.trim(.picture("a"), .end, n), project: &p, ripple: mode)
        #expect(abs(map(p).entries[0].outputEnd - Double(n) / 30) < 1e-9 && abs(p.cuts[0].out - shown) < 1e-9)
        let full = Int(whole.entries[0].duration * 30)
        _ = try PrecisionPicture.apply(.trim(.picture("a"), .end, full), project: &p, ripple: mode)
        #expect(abs(p.cuts[0].out - whole.entries[0].source(atOutput: Double(full) / 30)) < 1e-9)
        _ = try PrecisionPicture.apply(.trim(.picture("a"), .start, 20), project: &p, ripple: mode)
        #expect(abs(p.cuts[0].in - whole.entries[0].source(atOutput: 20.0 / 30)) < 1e-9)
    }

    @Test func aStillInARampShowsTheRightPicture() throws {
        var p = Self.project()
        let entry = map(p).entries[0]
        let id = try FreezeFrame.insert(.at(2.5), seconds: 1, into: &p), still = try #require(p.cuts.first { $0.id == id })
        #expect(abs((still.freeze ?? 0) - entry.source(atOutput: 2.5)) < 1e-9 && still.ramp == nil && p.cuts[0].ramp == p.cuts[2].ramp)
        #expect(abs(map(p).entries[0].duration + map(p).entries[2].duration - entry.duration) < 1e-9)
    }

    @Test func backwardsItSlowsAtTheSamePlace() {
        let cut = Self.project { $0.cuts[0].in = 0.5; $0.cuts[0].ramp = SpeedRampPreset.easeIn.ramp(from: 0.5, to: 4) }.cuts[0]
        let back = ReverseClip.mirror(cut, source: "r", end: 6)
        #expect(abs(back.pace.length(from: back.in, to: back.out) - cut.pace.length(from: cut.in, to: cut.out)) < 1e-9)
        for s in [0.6, 1.1, 2.0, 3.9] { #expect(abs(back.pace.rate(at: 6 - s) - cut.pace.rate(at: s)) < 1e-6) }
        let twice = ReverseClip.mirror(back, source: "a", end: 6)
        let (now, before) = (twice.ramp?.points ?? [], cut.ramp?.points ?? [])
        #expect(now.map(\.speed) == before.map(\.speed) && !now.isEmpty)
        for (a, b) in zip(now, before) { #expect(abs(a.time - b.time) < 1e-9) }
    }

    @Test func zoomKeysAreOnTheirFrame() throws {
        let entry = map(Self.project()).entries[0], grid = FrameGrid(fps: 30)
        for frame in [0, 31, 77, 120] {
            let time = try #require(ZoomKeyframeEditing.sourceTime(frame: frame, entry: entry, grid: grid))
            let keys = ZoomKeyframeEditing.setting(1.5, at: time, keys: [], speed: entry.pace.rate(at: time), grid: grid)
            #expect(ZoomKeyframeEditing.keyIndex(at: time, keys: keys, speed: entry.pace.rate(at: time), grid: grid) == 0)
            let moved = ZoomKeyframeEditing.moving(from: time, toOutput: 3, keys: keys, entry: entry, grid: grid)
            #expect(abs(entry.output(atSource: moved[0].sourceTime) - 3) < 1e-9)
        }
    }

    @Test func pointsAreAddedChangedAndRemoved() {
        var ramp = Self.ramp((1, 1), (2, 0.5))
        ramp = ramp.setting(0.8, at: 2.01)
        ramp = ramp.setting(1.4, at: 3)
        #expect(ramp.points.map(\.speed) == [1, 0.8, 1.4] && ramp.points.map(\.time) == [1, 2, 3])
        #expect(ramp.removing(1)?.points.map(\.time) == [1, 3] && Self.ramp((1, 2)).removing(0) == nil)
        #expect(ramp.speed(at: 0) == 1 && ramp.speed(at: 9) == 1.4 && abs(ramp.speed(at: 1.5) - 0.9) < 1e-9)
    }
}
