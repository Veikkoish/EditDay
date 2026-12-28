import Foundation
import Testing
@testable import EditDayCore

@Suite struct FreezeFrameTests {
    /// 0–4 s and 5–9 s of a 10 s recording, one after the other.
    static func project(_ change: (inout Project) -> Void = { _ in }) -> Project {
        var p = TimelineBuilderTests.project(cuts: [Cut(id: "a", source: "a", in: 0, out: 4), Cut(id: "b", source: "a", in: 5, out: 9)])
        change(&p)
        return p
    }
    private func map(_ p: Project) -> TimelineMap { TimelineMap(cuts: TimelineBuilder.effectiveCuts(p)) }
    private func starts(_ p: Project) -> [Double] { map(p).entries.map { ($0.outputStart * 1000).rounded() / 1000 } }
    private func build(_ p: Project, words: Int = 18) -> RenderTimeline {
        TimelineBuilder.build(project: p, words: TimelineBuilderTests.words(words), captions: nil, style: .default)
    }

    // MARK: Data

    @Test func oldProjectsRoundTripAndAnOlderAppPlaysAsLong() throws {
        func json(_ data: Data) throws -> [String: JSONValue] { try JSONDecoder().decode([String: JSONValue].self, from: data) }
        let old = Data(#"{"id":"k1","source":"a","in":0,"out":4,"later":7}"#.utf8)
        let cut = try JSONDecoder().decode(Cut.self, from: old)
        #expect(cut.freeze == nil)
        #expect(try json(JSONEncoder().encode(cut)) == json(old))
        var p = Self.project()
        let id = try FreezeFrame.insert(.at(2), seconds: 3, into: &p)
        let still = try #require(p.cuts.first { $0.id == id })
        let saved = try json(JSONEncoder().encode(still))
        #expect(saved["freeze"] == .number(2) && saved["includeAudio"] == .bool(false))
        #expect(try JSONDecoder().decode(Cut.self, from: JSONEncoder().encode(still)) == still)
        // Without the field: three silent seconds of footage that exist.
        var known = still
        known.freeze = nil
        #expect(known.out - known.in == 3 && known.in >= 0 && known.out <= 10 && known.includeAudio == false)
    }

    // MARK: Insert

    @Test func inTheMiddleOfAClip() throws {
        var p = Self.project { $0.cuts[0].transition = ClipTransition(.dip); $0.cuts[0].fades = ClipFades(fadeIn: 0.5, fadeOut: 0.5) }
        let id = try FreezeFrame.insert(.at(1.5), seconds: 2, into: &p)
        #expect(p.cuts.count == 4 && p.cuts[1].id == id && starts(p) == [0, 1.5, 3.5, 6])
        #expect(p.cuts[0].out == 1.5 && p.cuts[2].in == 1.5 && p.cuts[2].out == 4 && p.cuts[1].freeze == 1.5)
        #expect(p.cuts[0].fades == ClipFades(fadeIn: 0.5) && p.cuts[1].fades == nil && p.cuts[2].fades == ClipFades(fadeOut: 0.5))
        #expect(p.cuts[1].transition == nil && p.cuts[2].transition == nil && Set(p.cuts.map(\.id)).count == 4)
        #expect(map(p).duration == 10)
    }

    @Test func atTheEdges() throws {
        var first = Self.project { $0.cuts[0].transition = ClipTransition(.dip) }
        let a = try FreezeFrame.insert(.at(0), seconds: 1, into: &first)
        #expect(first.cuts.map(\.id) == [a, "a", "b"] && first.cuts[0].transition != nil && first.cuts[1].transition == nil && first.cuts[0].freeze == 0)
        var last = Self.project()
        let b = try FreezeFrame.insert(.end(of: "a"), seconds: 1, into: &last)
        #expect(last.cuts.map(\.id) == ["a", b, "b"] && starts(last) == [0, 4, 5])
        // The last frame that shows, not the first one that was cut away.
        #expect(abs((last.cuts[1].freeze ?? 0) - (4 - 1.0 / 30)) < 1e-9)
        var end = Self.project()
        let c = try FreezeFrame.insert(.end(of: "b"), seconds: 5, into: &end)
        #expect(end.cuts.last?.id == c && map(end).duration == 13)
        // A recording that was never cut.
        var whole = Self.project { $0.cuts = [] }
        _ = try FreezeFrame.insert(.at(3), seconds: 1, into: &whole)
        #expect(whole.cuts.count == 3 && map(whole).duration == 11)
    }

    @Test func clipsWithAPlaceMoveAndKeepTheirGap() throws {
        var p = Self.project { $0.cuts[0].outputStart = 0; $0.cuts[1].outputStart = 5 }
        _ = try FreezeFrame.insert(.at(2), seconds: 1, into: &p)
        #expect(p.cuts.map(\.outputStart) == [0, 2, 3, 6])
        #expect(throws: (any Error).self) { try FreezeFrame.insert(.at(5.5), seconds: 1, into: &p) }
    }

    @Test func whatCannotBeDoneChangesNothing() throws {
        var p = Self.project()
        let id = try FreezeFrame.insert(.at(2), seconds: 2, into: &p)
        let before = p
        for (place, seconds) in [(FreezeFrame.Place.at(3), 1.0), (.end(of: id), 1), (.at(99), 1), (.at(-1), 1), (.at(.nan), 1), (.end(of: "zz"), 1),
                                 (.at(1), 0), (.at(1), 500), (.at(1), .nan)] {
            #expect(throws: (any Error).self, "\(place) \(seconds)") { try FreezeFrame.insert(place, seconds: seconds, into: &p) }
        }
        #expect(p == before)
    }

    @Test func fastAndSlowClipsShowTheSamePictureAsBefore() throws {
        for speed in [0.5, 2, 3.7] {
            var p = Self.project { $0.cuts[0].speed = speed }
            let shown = map(p).entries[0].source(atOutput: 1)
            let id = try FreezeFrame.insert(.at(1), seconds: 1, into: &p)
            let entry = try #require(map(p).entries.first { $0.cutID == id })
            #expect(abs((entry.freeze ?? 0) - shown) < 1e-9 && entry.pace.isNormal && abs(entry.duration - 1) < 1e-9)
            #expect(p.cuts[0].speed == speed && p.cuts[2].speed == speed && abs(p.cuts[2].in - shown) < 1e-9)
        }
    }

    // MARK: Look

    @Test func itLooksLikeTheClipDoesThen() throws {
        var p = Self.project {
            $0.cuts[0].zoomKeyframes = [ZoomKeyframe(sourceTime: 0, scale: 1, interpolation: .linear), ZoomKeyframe(sourceTime: 4, scale: 2, interpolation: .linear)]
            $0.cuts[0].rotation = 90
            $0.cuts[0].flipX = true
            $0.cuts[0].adjust = ColorAdjust(exposure: 0.5)
        }
        let id = try FreezeFrame.insert(.at(2), seconds: 2, into: &p)
        let still = try #require(p.cuts.first { $0.id == id })
        #expect(still.zoomKeyframes?.map(\.scale) == [1.5] && still.rotation == 90 && still.flipX == true && still.adjust == p.cuts[0].adjust)
        // On its own clock it can still be zoomed.
        let entry = try #require(map(p).entries.first { $0.cutID == id })
        #expect(entry.source(atOutput: 3) == 2 && entry.cutTime(atOutput: 3) == still.in + 1)
    }

    // MARK: Things on it

    @Test func overlaysCaptionsMusicAndLayoutsLater() throws {
        var p = Self.project()
        var over = Cutaway(id: "over", start: .t(1), end: .t(3), kind: .photo, asset: "p.png"), late = Cutaway(id: "late", start: .t(5), end: .t(6), kind: .photo, asset: "p.png")
        over.manualRange = 1...3
        late.manualRange = 5...6
        p.cutaways = [over, late]
        p.captions.manual = [.init(text: "yo", start: 6, end: 7)]
        p.compositionSections = [.init(startMs: 0, endMs: 2500, mode: .hidden), .init(startMs: 5000, endMs: 6000, mode: .hidden)]
        _ = try FreezeFrame.insert(.at(2), seconds: 2, into: &p)
        #expect(p.cutaways[1].manualRange == 7...8 && p.captions.manual[0].start == 8)
        #expect(p.compositionSections?.last?.startMs == 7000 && p.compositionSections?.first?.endMs == 4500)
    }

    @Test func noWordsAndNoCaptionsOnIt() throws {
        var p = Self.project()
        let before = build(p)
        // Between w3 (1.5–1.9) and w4 (2.0–2.4).
        _ = try FreezeFrame.insert(.at(2), seconds: 2, into: &p)
        let after = build(p)
        #expect(after.captions.allSatisfy { $0.end <= 2 + 0.05 || $0.start >= 4 - 1e-6 }, "\(after.captions.map { ($0.text, $0.start, $0.end) })")
        #expect(before.captions.map(\.text).joined(separator: " ") == after.captions.map(\.text).joined(separator: " "), "nothing is said twice or lost")
        #expect(after.segments.map(\.freeze) == [nil, 2, nil, nil])
    }

    // MARK: Edits

    @Test(arguments: [PrecisionRipple.everything, .standard]) func bothEdgesCanBeDragged(_ mode: PrecisionRipple) throws {
        var p = Self.project { $0.cuts = [Cut(id: "a", source: "a", in: 0, out: 4)] }
        let id = try FreezeFrame.insert(.end(of: "a"), seconds: 2, into: &p)
        let moment = p.cuts[1].freeze
        // Far longer than the recording.
        _ = try PrecisionPicture.apply(.trim(.picture(id), .end, 30 * 30), project: &p, ripple: mode)
        #expect(abs(map(p).entries[1].duration - 26) < 1e-6 && p.cuts[1].freeze == moment && p.cuts[1].in >= 0)
        _ = try PrecisionPicture.apply(.trim(.picture(id), .end, 5 * 30), project: &p, ripple: mode)
        #expect(abs(map(p).entries[1].duration - 1) < 1e-6)
        _ = try PrecisionPicture.apply(.trim(.picture(id), .start, 4 * 30 + 15), project: &p, ripple: mode)
        #expect(abs(map(p).entries.first { $0.cutID == id }!.duration - 0.5) < 1e-6)
    }

    @Test func lengthMovesWhatIsLater() throws {
        var p = Self.project()
        let id = try FreezeFrame.insert(.at(2), seconds: 2, into: &p)
        #expect(try FreezeFrame.setLength(5, ids: [id, "a"], project: &p) == 1)
        #expect(starts(p) == [0, 2, 7, 9] && map(p).duration == 13)
        #expect(try FreezeFrame.setLength(0.5, ids: [id], project: &p) == 1)
        #expect(starts(p) == [0, 2, 2.5, 4.5])
        #expect(try FreezeFrame.setLength(0.5, ids: [id], project: &p) == 0)
        #expect(throws: (any Error).self) { try FreezeFrame.setLength(0, ids: [id], project: &p) }
    }

    @Test func splitJoinDeleteAndSpeed() throws {
        var p = Self.project()
        let id = try FreezeFrame.insert(.at(2), seconds: 2, into: &p)
        let whole = p
        _ = try PrecisionPicture.apply(.split(.picture(id), 90), project: &p)
        #expect(p.cuts.count == 5 && p.cuts[1].freeze == 2 && p.cuts[2].freeze == 2 && starts(p) == [0, 2, 3, 4, 6])
        _ = try PrecisionPicture.apply(.joinPictures([p.cuts[1].id, p.cuts[2].id]), project: &p)
        #expect(starts(p) == starts(whole))
        // A still never joins the footage beside it.
        #expect(throws: (any Error).self) { try PrecisionPicture.apply(.joinPictures(["a", id]), project: &p) }
        #expect(ClipSpeedEditing.setSpeed(2, ids: [id], project: &p) == 0)
        _ = try PrecisionPicture.apply(.delete(.picture(id)), project: &p, ripple: .everything)
        #expect(map(p).duration == 8 && !p.cuts.contains { $0.freeze != nil })
    }

    @Test func wordsAreCutAndBroughtBackAroundIt() throws {
        var p = Self.project()
        let id = try FreezeFrame.insert(.at(2), seconds: 2, into: &p)
        let still = p.cuts[1], words = TimelineBuilderTests.words(18).words
        // Word 3 is right before it, word 4 right after it.
        for word in [3, 4] { p.cuts = CutEditor.removeWords(word...word, words: words, cuts: p.cuts, sourceId: "a") }
        #expect(p.cuts.first { $0.id == id } == still, "\(p.cuts)")
        #expect(map(p).duration < 9.3 && map(p).duration > 8.8, "\(map(p).duration)")
        p.cuts = CutEditor.restoreWords(3...4, words: words, cuts: p.cuts, sourceId: "a", sourceDuration: 10)
        #expect(p.cuts.filter { $0.freeze != nil } == [still] && abs(map(p).duration - 10) < 0.15, "\(p.cuts)")
    }

    @Test func aNewCutListKeepsItWhereItsMomentPlays() throws {
        var p = Self.project()
        _ = try FreezeFrame.insert(.at(2), seconds: 2, into: &p)
        let stills = FreezeFrame.takeOut(of: &p)
        #expect(stills.count == 1 && map(p).duration == 8)
        p.cuts = [Cut(id: "n", source: "a", in: 1, out: 3)]
        FreezeFrame.putBack(stills, into: &p)
        #expect(p.cuts.count == 3 && p.cuts[1].freeze == 2 && starts(p) == [0, 1, 3])
        let again = FreezeFrame.takeOut(of: &p)
        p.cuts = [Cut(id: "n", source: "a", in: 5, out: 6)]
        FreezeFrame.putBack(again, into: &p)
        #expect(p.cuts.count == 1, "its moment is not in the video any more")
    }

    /// Many random edits: every still keeps its moment and its silence, ids stay unique, nothing overlaps.
    @Test func randomEditsKeepTheTimelineWhole() throws {
        var random = SplitMix(state: 7)
        for _ in 0..<60 {
            var p = Self.project { if Bool.random(using: &random) { $0.cuts[0].outputStart = 0; $0.cuts[1].outputStart = 4.5 } }
            for _ in 0..<8 {
                let entries = map(p).entries, entry = entries[Int.random(in: 0..<entries.count, using: &random)]
                let frame = Int.random(in: 0...Int(map(p).duration * 30), using: &random)
                switch Int.random(in: 0..<5, using: &random) {
                case 0: _ = try? FreezeFrame.insert(.at(Double(frame) / 30), seconds: 0.7, into: &p)
                case 1: _ = try? FreezeFrame.insert(.end(of: entry.cutID), seconds: 1.3, into: &p)
                case 2: _ = try? PrecisionPicture.apply(.split(.picture(entry.cutID), frame), project: &p)
                case 3: _ = try? PrecisionPicture.apply(.trim(.picture(entry.cutID), .end, frame), project: &p, ripple: .everything)
                default: _ = try? PrecisionPicture.apply(.trim(.picture(entry.cutID), .start, frame), project: &p, ripple: .everything)
                }
                let now = map(p).entries
                #expect(Set(p.cuts.map(\.id)).count == p.cuts.count && now.count == p.cuts.count)
                #expect(zip(now, now.dropFirst()).allSatisfy { $0.outputEnd <= $1.outputStart + 1e-6 })
                for cut in p.cuts {
                    guard let moment = cut.freeze else { continue }
                    #expect(cut.includeAudio == false && cut.effectiveSpeed == 1 && cut.in >= 0 && moment >= 0 && moment <= 10)
                }
            }
        }
    }
}
