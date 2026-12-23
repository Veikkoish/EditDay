import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// Random edits through a real session: every one can be undone and redone exactly, the file always holds what the
/// session shows, and a clip's colour and speed stay with its footage.
@Suite struct SessionPropertyTests {
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (state ^ (state >> 33)) &* 0xFF51_AFD7_ED55_8CCD
        }
    }

    static let seeds = ProcessInfo.processInfo.environment["EDITDAY_SEEDS"].flatMap(Int.init) ?? 6

    /// The colour of the footage at whole half seconds of the source, where it is shown exactly once.
    static func colours(_ p: Project, skipping: Set<String> = []) -> [Int: Double] {
        var out: [Int: Double] = [:]
        for half in 0..<60 {
            let t = Double(half) / 2 + 0.13
            let clips = p.cuts.filter { $0.source == "a" && $0.in < t && t < $0.out }
            if clips.count == 1, !skipping.contains(clips[0].id) { out[half] = clips[0].adjust?.exposure ?? 0 }
        }
        return out
    }

    /// Without the version number, which only ever goes up.
    static func plain(_ p: Project) -> Project { var p = p; p.version = 0; return p }

    static func edit(_ session: ProjectSession, _ r: inout Seeded) async throws {
        let state = await session.state()
        let content = state.content, base = state.base, fps = state.content.timeline.fps
        let entry = content.map.entries.randomElement(using: &r)
        let overlay = content.timeline.cutaways.randomElement(using: &r)
        let frame = Int.random(in: 0...max(1, Int(content.duration * fps)), using: &r)
        let word = Int.random(in: 0..<56, using: &r)
        switch Int.random(in: 0..<12, using: &r) {
        case 0: _ = try await session.removeWords(word...(word + 2), wordsDigest: content.wordsDigest, expected: base)
        case 1: _ = try await session.restoreWords(word...(word + 3), wordsDigest: content.wordsDigest, expected: base)
        case 2, 3: if let entry { _ = try await session.applyPrecision(.split(.picture(entry.cutID), Int((entry.outputStart + entry.duration / 2) * fps)), base: base) }
        case 4: if let entry { _ = try await session.applyPrecision(.trim(.picture(entry.cutID), .start, Int(entry.outputStart * fps) + 9), base: base) }
        case 5: if let entry { _ = try await session.applyPrecision(.movePicture(entry.cutID, startFrame: frame), base: base) }
        case 6: if let entry { _ = try await session.setCutSpeed(ids: [entry.cutID], speed: [1.0, 2].randomElement(using: &r)!, expected: base) }
        case 7: if let overlay { _ = try await session.applyPrecision(.moveGraphic(overlay.id, startFrame: frame, lane: overlay.lane), base: base) }
        case 8: if let overlay { _ = try await session.applyPrecision(.split(.graphic(overlay.id), Int((overlay.outputStart + overlay.duration / 2) * fps)), base: base) }
        case 9: if let overlay {
            let copy = try await session.copyOverlays(ids: [overlay.id])
            _ = try await session.pasteOverlays(copy, at: Double(frame) / fps, expected: base)
        }
        case 10: if let overlay { _ = try await session.removeCutaway(id: overlay.id, expected: base) }
        default: if let entry { _ = try await session.applyPrecision(.delete(.picture(entry.cutID)), base: base) }
        }
    }

    @Test(arguments: 0..<seeds) func editsUndoAndRedoExactly(seed: Int) async throws {
        let env = try TimelineE2EProject.make(ignoreEnvironment: true)
        defer { withExtendedLifetime(env) {} }
        var r = Seeded(state: UInt64(seed) &* 104_729 &+ 11)
        try env.store.mutate(command: "colours") { p in
            p.cuts = (0..<4).map { i in
                var cut = Cut(id: "c\(i + 1)", source: "a", in: Double(i) * 7.5, out: Double(i + 1) * 7.5)
                cut.adjust = ColorAdjust(exposure: Double(i + 1) / 10)
                return cut
            }
            return "colours"
        }
        let session = try await ProjectSession.open(env.dir, watch: false)
        var states = [await session.snapshot.project]
        for _ in 0..<8 {
            let before = await session.snapshot
            do { try await Self.edit(session, &r) } catch {
                #expect(await session.snapshot == before, "a refused edit changed the project: \(error)")
                continue
            }
            let after = await session.snapshot
            guard after.version != before.version else { continue }
            states.append(after.project)
            #expect(try env.store.load() == after.project)
            // Footage keeps its colour; what comes back takes the colour of a clip next to it.
            let old = Self.colours(before.project), had = before.project.cuts.contains { $0.source == "a" }
            for (half, colour) in Self.colours(after.project) {
                #expect(old[half].map { $0 == colour } ?? (colour != 0 || !had), "footage at \(Double(half) / 2) s, after \(after.project.cuts.map { ($0.id, $0.in, $0.out, $0.adjust?.exposure ?? 0) })")
            }
        }
        try #require(states.count > 2)
        for expected in states.dropLast().reversed() { #expect(Self.plain(try await session.undo().project) == Self.plain(expected)) }
        for expected in states.dropFirst() { #expect(Self.plain(try await session.redo().project) == Self.plain(expected)) }
        let reopened = try await ProjectSession.open(env.dir, watch: false)
        #expect(await reopened.content.timeline == session.content.timeline)
    }

    /// The edits `edit` leaves out: between tracks, several at once, captions, animation, suggestions.
    static func otherEdit(_ session: ProjectSession, _ r: inout Seeded) async throws {
        let state = await session.state()
        let content = state.content, base = state.base, fps = state.content.timeline.fps
        let entry = content.map.entries.randomElement(using: &r)
        let overlay = content.timeline.cutaways.randomElement(using: &r)
        let frame = Int.random(in: 0...max(1, Int(content.duration * fps)), using: &r)
        let cards = content.inputs.detailed.cards, digest = content.wordsDigest
        let card = cards.isEmpty ? 0 : Int.random(in: cards.indices, using: &r)
        let targets = Set((content.map.entries.map { PrecisionTarget.picture($0.cutID) } + content.timeline.cutaways.map { .graphic($0.id) })
            .shuffled(using: &r).prefix(2))
        switch Int.random(in: 0..<15, using: &r) {
        case 0: if let entry { _ = try await session.applyPrecision(.pictureToVideo(entry.cutID, startFrame: frame, lane: -1), base: base) }
        case 1: if let overlay { _ = try await session.applyPrecision(.videoToPicture(overlay.id, startFrame: frame), base: base) }
        case 2: _ = try await session.applyPrecision(.deleteMany(targets), base: base)
        case 3: _ = try await session.applyPrecision(.moveMany(targets, by: Double(Int.random(in: -60...60, using: &r)) / fps), base: base)
        case 4: if let overlay { _ = try await session.applyPrecision(.duplicateGraphic(overlay.id, startFrame: frame), base: base) }
        case 5: if let overlay { _ = try await session.applyPrecision(.trim(.graphic(overlay.id), .start, Int(overlay.outputStart * fps) + 5), base: base) }
        case 6: if let overlay { _ = try await session.applyPrecision(.trim(.graphic(overlay.id), .end, Int(overlay.outputEnd * fps) + 12), base: base) }
        case 7: if !cards.isEmpty {
            _ = try await session.setCaptionText(card: card, text: ["", "new words", nil].randomElement(using: &r)!, wordsDigest: digest,
                                                 start: cards[card].start, end: cards[card].end, expected: base)
        }
        case 8: if !cards.isEmpty, let first = cards[card].firstWord {
            _ = try await session.splitCaption(card: card, beforeWord: first + 1, wordsDigest: digest, expected: base)
        }
        case 9: if !cards.isEmpty {
            _ = try await session.mergeCaption(card: card, wordsDigest: digest, expected: base)
        }
        case 10: if let overlay {
            let keys = [OverlayKeyframe(time: 0, transform: .init(scale: 0.5)), OverlayKeyframe(time: 0.5, transform: .init(x: 0.1))]
            _ = try await session.setOverlayKeyframes(id: overlay.id, keys: keys, expected: base)
        }
        case 11: if let overlay { _ = try await session.setOverlayFades(id: overlay.id, fades: ClipFades(fadeIn: 0.2, fadeOut: 0.2), expected: base) }
        case 12: if let one = EditorSuggestions.list(content).randomElement(using: &r) {
            _ = one.canAccept ? try await session.acceptSuggestion(id: one.id, expected: base, wordsDigest: digest ?? "")
                : try await session.dismissSuggestion(id: one.id, expected: base, wordsDigest: digest ?? "")
        }
        case 13: _ = try await session.applyPrecision(.joinPictures(Set(content.map.entries.prefix(2).map(\.cutID))), base: base)
        default: _ = try await session.setWordText(Int.random(in: 0..<56, using: &r), text: "word", wordsDigest: digest, expected: base)
        }
    }

    /// What must hold for any timeline an edit leaves behind.
    static func problems(_ content: SessionContent) -> [String] {
        var out: [String] = []
        let project = content.inputs.project, frame = 1 / content.timeline.fps
        let lengths = Dictionary(project.sources.map { ($0.id, $0.duration) }, uniquingKeysWith: { a, _ in a })
        for cut in project.cuts where !(cut.in >= 0 && cut.out > cut.in && cut.out <= (lengths[cut.source] ?? 0) + frame) {
            out.append("clip \(cut.id) uses \(cut.in)–\(cut.out)")
        }
        func overlaps(_ what: String, _ ranges: [(String, Double, Double)]) {
            let sorted = ranges.sorted { $0.1 < $1.1 }
            for r in sorted where !(r.1 >= -1e-6 && r.2 > r.1) { out.append("\(what) \(r.0) lasts \(r.1)–\(r.2)") }
            for (a, b) in zip(sorted, sorted.dropFirst()) where b.1 < a.2 - 1e-3 {
                out.append("\(what)s \(a.0) (\(a.1)–\(a.2)) and \(b.0) (\(b.1)–\(b.2)) overlap")
            }
        }
        overlaps("clip", content.map.entries.map { ($0.cutID, $0.outputStart, $0.outputEnd) })
        overlaps("caption", content.captions.map { ($0.text, $0.outputStart, $0.outputEnd) })
        for lane in Set(content.timeline.cutaways.map(\.lane)) {
            overlaps("lane \(lane) overlay", content.timeline.cutaways.filter { $0.lane == lane }.map { ($0.id, $0.outputStart, $0.outputEnd) })
        }
        for ids in [project.cuts.map(\.id), project.cutaways.map(\.id)] where Set(ids).count != ids.count { out.append("ids repeat: \(ids)") }
        return out
    }

    @Test(arguments: 0..<seeds) func anyEditLeavesAValidTimeline(seed: Int) async throws {
        let env = try TimelineE2EProject.make(ignoreEnvironment: true)
        defer { withExtendedLifetime(env) {} }
        var r = Seeded(state: UInt64(seed) &* 15_485_863 &+ 3)
        let session = try await ProjectSession.open(env.dir, watch: false)
        try #require(Self.problems(await session.content).isEmpty)
        var states = [await session.snapshot.project]
        for _ in 0..<12 {
            let before = await session.snapshot
            do {
                if Bool.random(using: &r) { try await Self.otherEdit(session, &r) } else { try await Self.edit(session, &r) }
            } catch {
                #expect(await session.snapshot == before, "a refused edit changed the project: \(error)")
                continue
            }
            guard await session.snapshot.version != before.version else { continue }
            states.append(await session.snapshot.project)
            let problems = Self.problems(await session.content)
            let last = try await session.history(limit: 1).first
            #expect(problems.isEmpty, "after \(last.map { "\($0)" } ?? "")")
            guard problems.isEmpty else { return }
        }
        for expected in states.dropLast().reversed() { #expect(Self.plain(try await session.undo().project) == Self.plain(expected)) }
        for expected in states.dropFirst() { #expect(Self.plain(try await session.redo().project) == Self.plain(expected)) }
    }
}
