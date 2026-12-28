import Foundation
import Testing
@testable import EditDayCore

/// Random edits on random timelines (mixed speeds, gaps, trimmed and animated overlays, layouts, captions).
/// Whatever an edit does not touch must show exactly the same frames as before.
@Suite struct TimelineEditPropertyTests {
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Everything on screen at one moment.
    struct Shown {
        var picture: (source: String, time: Double, zoom: Double, turned: Double)?
        var overlays: [Int: (id: String, start: Double, end: Double, values: [Double])] = [:]
        var caption: String?
        var mode: CompositionSection.Mode?
    }

    static let fps = 30.0
    static func pick<T>(_ values: [T], _ r: inout Seeded) -> T { values[Int.random(in: 0..<values.count, using: &r)] }
    static func seconds(_ frames: Int) -> Double { Double(frames) / fps }

    static func project(_ r: inout Seeded) -> Project {
        var p = Project(id: "p", title: "p", sources: [
            Source(id: "a", mediaId: "a", path: "a.mov", duration: 20, hasAudio: true),
            Source(id: "b", mediaId: "b", path: "b.mov", role: .broll, duration: 20),
        ])
        // Clip lengths divide evenly by every speed used, and no footage plays twice.
        var pieces: [(source: String, low: Int, length: Int)] = [], low = 0
        for i in 0..<Int.random(in: 2...5, using: &r) {
            low += 6 * Int.random(in: 0...6, using: &r)
            let length = 6 * Int.random(in: 5...14, using: &r)
            pieces.append((i > 0 && Int.random(in: 0..<4, using: &r) == 0 ? "b" : "a", low, length))
            low += length
        }
        pieces.shuffle(using: &r)
        var at = 0
        let placed = Bool.random(using: &r)
        for (i, piece) in pieces.enumerated() {
            var cut = Cut(id: "c\(i)", source: piece.source, in: seconds(piece.low), out: seconds(piece.low + piece.length))
            let speed = pick([1.0, 1, 1, 2, 0.5, 1.5], &r)
            cut.speed = speed == 1 ? nil : speed
            if Bool.random(using: &r) {
                cut.zoomKeyframes = [ZoomKeyframe(sourceTime: seconds(piece.low + 5), scale: 1),
                                     ZoomKeyframe(sourceTime: seconds(piece.low + 25), scale: 2)]
            }
            if placed {
                at += pick([0, 0, 20], &r)
                cut.outputStart = seconds(at)
                at += Int((Double(piece.length) / speed).rounded())
            }
            // Each is one of a kind, so a copy is noticed (`problems`).
            cut.transition = ClipTransition(TransitionKind.known[i % 5], seconds: 0.3 + 0.35 * Double(i), extras: ["tag": .string(cut.id)])
            (cut.fades, cut.rotation) = (ClipFades(fadeIn: 0.1 + 0.01 * Double(i), fadeOut: 0.2 + 0.01 * Double(i)), piece.source == "a" ? 90 : 5)
            p.cuts.append(cut)
        }
        let total = Int((TimelineMap(cuts: p.cuts).duration * fps).rounded())
        for lane in [-1, 0, 1] {
            var from = Int.random(in: 0..<60, using: &r)
            for n in 0..<2 {
                let length = Int.random(in: 10...70, using: &r)
                guard from + length < total else { break }
                var c = Cutaway(id: "g\(lane)-\(n)", start: .t(1), end: .t(2), kind: .video, asset: "g\(lane)\(n).mov",
                                params: .object(["in": .number(1.5)]))
                c.lane = lane
                c.manualRange = seconds(from)...seconds(from + length)
                c.mediaOffset = seconds(pick([0, 15], &r))
                c.motion = Bool.random(using: &r) ? "slow-push" : nil
                c.transformKeyframes = [OverlayKeyframe(time: 0.2, transform: .init(x: 0)), OverlayKeyframe(time: 1.2, transform: .init(x: 0.5))]
                c.camera = [CameraKeyframe(time: 0, view: CameraView(zoom: 1)), CameraKeyframe(time: 2, view: CameraView(zoom: 3))]
                p.cutaways.append(c)
                from += length + Int.random(in: 0..<60, using: &r)
            }
        }
        let start = Int.random(in: 0..<(total / 2), using: &r)
        p.compositionSections = [.init(startMs: start * 1000 / 30, endMs: Int.random(in: (start + 10)..<total, using: &r) * 1000 / 30, mode: .hidden)]
        return p
    }

    static func build(_ p: Project) -> RenderTimeline {
        TimelineBuilder.build(project: p, words: words, captions: nil, style: .default)
    }

    /// One word every 0.4 s, with a pause after every fifth.
    static let words = WordTranscript(engine: "test", words: (0..<50).map {
        let start = Double($0) * 0.4 + 0.05
        return Word(text: "w\($0)", start: start, end: start + ($0 % 5 == 4 ? 0.1 : 0.35))
    })

    static func shown(_ t: Double, _ timeline: RenderTimeline) -> Shown {
        var out = Shown()
        if let s = timeline.segments.first(where: { $0.outputStart <= t && t < $0.outputStart + $0.duration }) {
            let time = s.sourceIn + (t - s.outputStart) * s.speed
            out.picture = (s.sourceId, time, ZoomKeyframe.scale(at: time, keys: s.zoomKeyframes ?? []), s.orientation?.rotation ?? 0)
        }
        for c in timeline.cutaways where c.outputStart <= t && t < c.outputEnd {
            let local = t - c.outputStart + c.mediaOffset
            out.overlays[c.lane] = (c.asset, c.outputStart, c.outputEnd, [
                c.assetIn + local, OverlayKeyframe.value(at: local, keys: c.transformKeyframes ?? []).x,
                CameraKeyframe.value(at: local, keys: c.camera ?? [])?.zoom ?? 0,
                c.motion == nil ? 0 : local / (c.pushDuration ?? c.duration)])
        }
        out.caption = timeline.captions.first { $0.start <= t && t < $0.end }.flatMap { c in c.tokens?.last { $0.start <= t }?.text ?? c.text }
        out.mode = timeline.compositionSection(atMs: Int((t * 1000).rounded()))?.mode
        return out
    }

    static func onEdge(_ t: Double, _ timeline: RenderTimeline) -> Bool {
        timeline.segments.contains { abs($0.outputStart - t) < 1e-3 || abs($0.outputStart + $0.duration - t) < 1e-3 }
            || timeline.cutaways.contains { abs($0.outputStart - t) < 1e-3 || abs($0.outputEnd - t) < 1e-3 }
    }

    enum Layer { case picture, overlays, caption, mode }

    /// Differences between `before` at t and `after` at `moved(t)`, for every frame middle where `moved` gives a time.
    static func differences(_ before: RenderTimeline, _ after: RenderTimeline, layers: Set<Layer> = [.picture, .overlays, .caption, .mode],
                            skipLane: Int? = nil, overlaysOutside: ClosedRange<Double>? = nil, then: ClosedRange<Double>? = nil,
                            moved: (Double) -> Double?) -> [String] {
        var out: [String] = [], offCaptions = 0
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-4 }
        for frame in 0..<Int(before.duration * fps) {
            let t = (Double(frame) + 0.5) / fps
            guard let u = moved(t) else { offCaptions = 0; continue }
            // Earlier edits can leave edges between frames; exactly on one, either side is right.
            guard !onEdge(t, before), !onEdge(u, after) else { continue }
            let a = shown(t, before), b = shown(u, after)
            if layers.contains(.picture) {
                let same = a.picture == nil ? b.picture == nil : b.picture.map { p in
                    a.picture.map { $0.source == p.source && near($0.time, p.time) && near($0.zoom, p.zoom) && $0.turned == p.turned } ?? false } ?? false
                if !same { out.append("picture at \(t): \(String(describing: a.picture)) → \(String(describing: b.picture))") }
            }
            if layers.contains(.overlays) {
                for lane in -1...1 where lane != skipLane {
                    let x = a.overlays[lane], y = b.overlays[lane]
                    if let range = overlaysOutside, let x, x.start < range.upperBound, x.end > range.lowerBound { continue }
                    if let range = then, let y, y.start < range.upperBound, y.end > range.lowerBound { continue }
                    if x == nil, y == nil { continue }
                    guard let x, let y, x.id == y.id, zip(x.values, y.values).allSatisfy(near) else {
                        out.append("overlay \(lane) at \(t): \(String(describing: x)) → \(String(describing: y))"); continue
                    }
                }
            }
            if layers.contains(.caption) {
                // Cards may hold a little longer or shorter next to an edit (closed gaps, minimum length), but not vanish.
                offCaptions = a.caption == b.caption ? 0 : offCaptions + 1
                if offCaptions >= 22 { out.append("caption at \(t): \(a.caption ?? "-") → \(b.caption ?? "-")") }
            }
            if layers.contains(.mode), a.picture != nil, a.mode != b.mode { out.append("mode at \(t): \(String(describing: a.mode)) → \(String(describing: b.mode))") }
        }
        return out
    }

    /// `EDITDAY_SEEDS=1000 swift test --filter TimelineEditPropertyTests` searches wider.
    static let seeds = ProcessInfo.processInfo.environment["EDITDAY_SEEDS"].flatMap(Int.init) ?? 50

    /// Runs `edit` on random projects; it returns the differences, or nil when the edit was refused.
    static func check(_ name: String, _ edit: (inout Project, RenderTimeline, inout Seeded) throws -> [String]?) {
        var ran = 0
        for seed in 0..<seeds {
            var r = Seeded(state: UInt64(seed) &* 7919)
            var p = project(&r)
            for _ in 0..<Int.random(in: 0...4, using: &r) { earlierEdit(&p, &r) }
            let before = p
            problems(p).forEach { Issue.record("\(name), seed \(seed), before the edit: \($0)") }
            do {
                guard let differences = try edit(&p, build(p), &r) else { continue }
                ran += 1
                let found = differences + problems(p)
                #expect(found.isEmpty, "\(name), seed \(seed): \(found.count) differences:\n\(found.prefix(3).joined(separator: "\n"))\nbefore \(before.cuts.map { ($0.id, $0.outputStart ?? -1, $0.in, $0.out, $0.effectiveSpeed) })\nsections \(before.compositionSections?.map { ($0.startMs, $0.endMs) } ?? []) → \(p.compositionSections?.map { ($0.startMs, $0.endMs) } ?? []), end \(before.timelineEnd ?? -1) → \(p.timelineEnd ?? -1)\nafter \(p.cuts.map { ($0.id, $0.outputStart ?? -1, $0.in, $0.out, $0.effectiveSpeed) })")
                if !found.isEmpty { return }
            } catch {
                #expect(p == before, "\(name), seed \(seed): refused but changed the project")
            }
        }
        #expect(ran > seeds / 5, "\(name) ran only \(ran) times")
    }

    /// What must hold on every timeline.
    static func problems(_ p: Project) -> [String] {
        var out: [String] = []
        let entries = TimelineMap(cuts: p.cuts).entries
        if Set(p.cuts.map(\.id)).count != p.cuts.count { out.append("double clip ids") }
        if Set(p.cutaways.map(\.id)).count != p.cutaways.count { out.append("double overlay ids") }
        if entries.count != p.cuts.count { out.append("empty clip") }
        for (cut, entry) in zip(p.cuts, entries) {
            if let start = cut.outputStart, abs(start - entry.outputStart) > 1e-6 { out.append("clip \(cut.id) overlaps the one before") }
            let length = p.sources.first { $0.id == cut.source }?.duration ?? 0
            if cut.in < -1e-9 || cut.out > length + 1e-6 { out.append("clip \(cut.id) outside its file") }
        }
        let transitions = p.cuts.compactMap(\.transition)
        if Set(transitions.map { $0.extras["tag"]?.stringValue }).count != transitions.count { out.append("a transition was copied") }
        // A cut inside a clip never fades: each fade stays at one end of what was its clip.
        for ends in [p.cuts.compactMap { $0.fades?.fadeIn }, p.cuts.compactMap { $0.fades?.fadeOut }].map({ $0.filter { $0 > 0 } })
        where Set(ends).count != ends.count { out.append("a fade was copied") }
        let joins = p.clipJoins
        for (i, join) in joins.enumerated() {
            let taken = join.seconds / 2 + (i + 1 < joins.count ? joins[i + 1].seconds / 2 : 0)
            if taken > entries[i].duration + 1e-9 { out.append("transitions overlap in \(join.id)") }
            if join.isDrawn, i == 0 || abs(entries[i - 1].outputEnd - entries[i].outputStart) > 1e-4 { out.append("a transition over a gap") }
        }
        for c in p.cutaways where c.mediaOffset < 0 { out.append("overlay \(c.id) starts before its media") }
        for lane in -1...1 {
            let ranges = p.cutaways.filter { $0.lane == lane }.compactMap(\.manualRange).sorted { $0.lowerBound < $1.lowerBound }
            for (a, b) in zip(ranges, ranges.dropFirst()) where b.lowerBound < a.upperBound - 1e-6 { out.append("overlays overlap on \(lane)") }
        }
        if (try? JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))) != p { out.append("changes when saved") }
        return out
    }

    /// Any edit, so that later checks start from timelines that were worked on. Refusals are fine.
    static func earlierEdit(_ p: inout Project, _ r: inout Seeded) {
        let t = build(p), frame = Int.random(in: 0...max(1, Int(t.duration * 30)), using: &r)
        guard let e = anyPicture(p, &r) else { return }
        let overlay = t.cutaways.randomElement(using: &r)?.id ?? ""
        switch Int.random(in: 0..<9, using: &r) {
        case 0: _ = try? PrecisionPicture.apply(.split(.picture(e.cutID), Int((e.outputStart + e.duration / 2) * 30)), project: &p, timeline: t)
        case 1: _ = try? PrecisionPicture.apply(.trim(.picture(e.cutID), .start, Int(e.outputStart * 30) + 6), project: &p, timeline: t)
        case 2: _ = try? PrecisionPicture.apply(.trim(.picture(e.cutID), .end, Int(e.outputEnd * 30) - 6), project: &p, timeline: t)
        case 3: try? PrecisionPicture.move(e.cutID, frame: frame, project: &p, timeline: t)
        case 4: _ = ClipSpeedEditing.setSpeed(pick([1.0, 2], &r), ids: [e.cutID], project: &p)
        case 5: _ = try? PrecisionOverlay.apply(.split(.graphic(overlay), frame), project: &p, timeline: t)
        case 6: _ = try? PrecisionOverlay.apply(.trim(.graphic(overlay), .start, frame), project: &p, timeline: t)
        case 7: _ = try? PrecisionGroup.apply(.duplicateGraphic(overlay, startFrame: frame), project: &p, timeline: t)
        default: cutWords(&p, &r)
        }
    }

    static func cutWords(_ p: inout Project, _ r: inout Seeded) {
        let first = Int.random(in: 0..<45, using: &r), before = p
        let cuts = CutEditor.removeWords(first...(first + Int.random(in: 0...3, using: &r)), words: words.words, cuts: p.cuts, sourceId: "a")
        guard !cuts.isEmpty else { return }
        p.cuts = cuts
        PrecisionPicture.rippleTranscript(&p, from: before)
    }

    static func anyPicture(_ p: Project, _ r: inout Seeded) -> TimelineMap.Entry? { TimelineMap(cuts: p.cuts).entries.randomElement(using: &r) }

    @Test func splittingChangesNothingOnScreen() {
        Self.check("split picture") { p, t, r in
            guard let e = Self.anyPicture(p, &r) else { return nil }
            let frame = Int.random(in: Int(e.outputStart * 30)...Int(e.outputEnd * 30), using: &r)
            _ = try PrecisionPicture.apply(.split(.picture(e.cutID), frame), project: &p, timeline: t)
            return Self.differences(t, Self.build(p)) { $0 }
        }
        Self.check("split overlay") { p, t, r in
            guard let c = t.cutaways.randomElement(using: &r) else { return nil }
            let frame = Int.random(in: Int(c.outputStart * 30)...Int(c.outputEnd * 30), using: &r)
            _ = try PrecisionOverlay.apply(.split(.graphic(c.id), frame), project: &p, timeline: t)
            return Self.differences(t, Self.build(p)) { $0 }
        }
    }

    @Test func trimmingTouchesOnlyTheTrimmedPart() {
        for edge in [PrecisionEdge.start, .end] {
            Self.check("trim picture \(edge)") { p, t, r in
                guard let e = Self.anyPicture(p, &r) else { return nil }
                let old = edge == .start ? e.outputStart : e.outputEnd
                _ = try PrecisionPicture.apply(.trim(.picture(e.cutID), edge, Int(old * 30) + Int.random(in: -30...30, using: &r)), project: &p, timeline: t)
                guard let n = TimelineMap(cuts: p.cuts).entries.first(where: { $0.cutID == e.cutID }) else { return ["clip gone"] }
                let new = edge == .start ? n.outputStart : n.outputEnd
                return Self.differences(t, Self.build(p)) { $0 > min(old, new) - 1e-9 && $0 < max(old, new) + 1e-9 ? nil : $0 }
            }
            Self.check("trim overlay \(edge)") { p, t, r in
                guard let c = t.cutaways.randomElement(using: &r) else { return nil }
                let old = edge == .start ? c.outputStart : c.outputEnd
                _ = try PrecisionOverlay.apply(.trim(.graphic(c.id), edge, Int(old * 30) + Int.random(in: -30...30, using: &r)), project: &p, timeline: t)
                let after = Self.build(p)
                guard let n = after.cutaways.first(where: { $0.id == c.id }) else { return ["overlay gone"] }
                let new = edge == .start ? n.outputStart : n.outputEnd
                return Self.differences(t, after, skipLane: c.lane) { $0 }
                    + Self.differences(t, after, layers: [.overlays]) { $0 > min(old, new) - 1e-9 && $0 < max(old, new) + 1e-9 ? nil : $0 }
            }
        }
    }

    @Test func movingAPictureLeavesTheOtherTracks() {
        Self.check("move picture") { p, t, r in
            guard let e = Self.anyPicture(p, &r) else { return nil }
            try PrecisionPicture.move(e.cutID, frame: Int.random(in: 0...Int(t.duration * 30) + 60, using: &r), project: &p, timeline: t)
            let after = Self.build(p)
            guard let n = TimelineMap(cuts: p.cuts).entries.first(where: { $0.cutID == e.cutID }) else { return ["clip gone"] }
            return Self.differences(t, after, layers: [.overlays, .caption]) { $0 < after.duration ? $0 : nil }
                + Self.differences(t, after, layers: [.picture]) {
                    $0 >= e.outputStart && $0 < e.outputEnd ? $0 - e.outputStart + n.outputStart : ($0 >= n.outputStart && $0 < n.outputEnd ? nil : ($0 < after.duration ? $0 : nil))
                }
        }
    }

    @Test func deletingAPictureClosesTheGapForEverything() {
        Self.check("delete picture") { p, t, r in
            guard let e = Self.anyPicture(p, &r) else { return nil }
            _ = try PrecisionPicture.apply(.delete(.picture(e.cutID)), project: &p, timeline: t)
            return Self.differences(t, Self.build(p), overlaysOutside: e.outputStart...e.outputEnd) {
                $0 < e.outputStart ? $0 : ($0 < e.outputEnd ? nil : $0 - e.duration)
            }
        }
    }

    @Test func insertingFootageMovesEverythingAfterItOnce() {
        let source = Source(id: "n", mediaId: "n", path: "n.mov", role: .broll, duration: 2)
        Self.check("insert") { p, t, r in
            try PrecisionPicture.insert(source, into: &p, at: Double.random(in: 0...t.duration, using: &r))
            guard let n = TimelineMap(cuts: p.cuts).entries.first(where: { $0.sourceId == "n" }) else { return ["not inserted"] }
            return Self.differences(t, Self.build(p), overlaysOutside: n.outputStart...n.outputStart) {
                abs($0 - n.outputStart) < 0.02 ? nil : ($0 < n.outputStart ? $0 : $0 + n.duration)
            }
        }
    }

    @Test func aSpeedChangeMovesWhatFollows() {
        Self.check("speed") { p, t, r in
            guard let e = Self.anyPicture(p, &r) else { return nil }
            _ = ClipSpeedEditing.setSpeed(3, ids: [e.cutID], project: &p)
            guard let n = TimelineMap(cuts: p.cuts).entries.first(where: { $0.cutID == e.cutID }) else { return ["clip gone"] }
            return Self.differences(t, Self.build(p), overlaysOutside: e.outputStart...e.outputEnd,
                                    then: n.outputStart...n.outputEnd) {
                $0 < e.outputStart ? $0 : ($0 < e.outputEnd ? nil : $0 - e.outputEnd + n.outputEnd)
            }
        }
    }

    @Test func aVideoDroppedOnV1CoversOnlyItsOwnTime() {
        let source = Source(id: "n", mediaId: "n", path: "n.mov", role: .broll, duration: 30)
        Self.check("video to V1") { p, t, r in
            for i in p.cutaways.indices { p.cutaways[i].transformKeyframes = nil; p.cutaways[i].camera = nil; p.cutaways[i].motion = nil }
            let t = Self.build(p)
            guard let c = t.cutaways.randomElement(using: &r) else { return nil }
            let frame = Int.random(in: 0...Int(t.duration * 30), using: &r)
            do { try PrecisionPicture.fromVideo(c.id, frame: frame, source: source, project: &p, timeline: t) } catch { return nil }
            let after = Self.build(p), start = Self.seconds(frame)
            return Self.differences(t, after, layers: [.picture]) { $0 > start - 0.05 && $0 < start + c.duration + 0.05 ? nil : $0 }
                + Self.differences(t, after, layers: [.overlays, .caption], skipLane: c.lane) { $0 }
        }
    }

    @Test func aGroupMovesTogetherAndNothingElseDoes() {
        Self.check("move group") { p, t, r in
            guard let e = Self.anyPicture(p, &r), let c = t.cutaways.randomElement(using: &r) else { return nil }
            let delta = Self.seconds(Int.random(in: -20...60, using: &r))
            _ = try PrecisionGroup.apply(.moveMany([.picture(e.cutID), .graphic(c.id)], by: delta), project: &p, timeline: t)
            let after = Self.build(p)
            return Self.differences(t, after, layers: [.overlays, .caption], skipLane: c.lane) { $0 < after.duration ? $0 : nil }
                + Self.differences(t, after, layers: [.picture]) { $0 >= e.outputStart && $0 < e.outputEnd ? $0 + delta : nil }
        }
    }

    @Test func joiningWhatWasSplitChangesNothing() {
        Self.check("split and join") { p, t, r in
            guard let e = Self.anyPicture(p, &r) else { return nil }
            _ = try PrecisionPicture.apply(.split(.picture(e.cutID), Int((e.outputStart + e.duration / 2) * 30)), project: &p, timeline: t)
            guard let i = p.cuts.firstIndex(where: { $0.id == e.cutID }), i + 1 < p.cuts.count else { return ["split lost"] }
            let ids: Set<String> = [p.cuts[i].id, p.cuts[i + 1].id]
            _ = try PrecisionPicture.apply(.joinPictures(ids), project: &p, timeline: Self.build(p))
            return Self.differences(t, Self.build(p)) { $0 }
        }
    }

    /// Words after a cut keep their pictures; restoring the words gives the picture back.
    @Test func cuttingWordsKeepsTheRestTogether() {
        Self.check("cut words") { p, t, r in
            let old = TimelineMap(cuts: p.cuts), before = p.cuts
            Self.cutWords(&p, &r)
            guard p.cuts != before else { return nil }
            let new = TimelineMap(cuts: p.cuts), after = Self.build(p)
            func moved(_ time: Double) -> Double? {
                guard let e = old.entries.first(where: { $0.outputStart <= time && time < $0.outputEnd }) else { return nil }
                let source = e.source(atOutput: time)
                return new.entries.first { $0.sourceId == e.sourceId && $0.sourceIn <= source && source < $0.sourceOut }?.output(atSource: source)
            }
            return Self.differences(t, after, layers: [.picture, .caption, .mode], moved: moved)
        }
    }
}
