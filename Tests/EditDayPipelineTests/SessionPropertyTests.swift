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
}
