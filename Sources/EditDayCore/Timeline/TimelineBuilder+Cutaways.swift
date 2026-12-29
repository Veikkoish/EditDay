import Foundation

/// A project cutaway that will not be rendered, and why.
public struct DroppedCutaway: Codable, Sendable, Equatable {
    public enum Reason: String, Codable, Sendable {
        case unsupportedKind, unsupportedPlacement, missingAsset
        /// A word anchor without words, or a word index out of range.
        case invalidAnchor
        /// Nothing of the range is left in the kept output.
        case fullyCut
        /// No positive output duration remains.
        case tooShort
    }

    public var id: String
    public var reason: Reason
    /// One-line human-readable note.
    public var note: String

    public init(id: String, reason: Reason, note: String) {
        self.id = id; self.reason = reason; self.note = note
    }
}

extension TimelineBuilder {
    /// Default minimum for interactive handles. Rendering accepts any positive range.
    public static let minCutawayDuration = 1.0 / 30

    /// Output range a cutaway's anchors map to, on its own: no asset check and no overlap truncation.
    /// Nil when an anchor does not resolve or nothing of the range is kept.
    public static func soloOutputRange(of c: Cutaway, project: Project, words: WordTranscript?) -> ClosedRange<Double>? {
        if let range = c.manualRange { return range }
        let talent = talentSource(project)?.id ?? words?.source ?? ""
        if let pair = anchoredWords(c, words: words) {
            return anchoredRange(pair.0, pair.1, sourceId: words?.source ?? talent, map: TimelineMap(cuts: effectiveCuts(project)))
        }
        guard let start = sourcePoint(c.start, isEnd: false, words: words, talent: talent),
              let end = sourcePoint(c.end, isEnd: true, words: words, talent: talent),
              start.source == end.source else { return nil }
        return outputRange(source: start.source, from: start.time, to: end.time,
                           map: TimelineMap(cuts: effectiveCuts(project)))
    }

    /// Output time at which an anchor happens; nil when its word (or instant) is cut or out of range.
    public static func outputTime(of anchor: Anchor, project: Project, words: WordTranscript?) -> Double? {
        let map = TimelineMap(cuts: effectiveCuts(project))
        let talent = talentSource(project)?.id ?? words?.source ?? ""
        switch anchor {
        case .t(let t): return map.outputTime(forSource: talent, time: t)
        case .word(let i):
            guard let words else { return nil }
            return map.outputStart(ofWord: i, in: words.words, sourceId: words.source ?? talent)
        }
    }

    /// Maps project cutaways to output time. Word anchors resolve in the transcript's source, `t` anchors in
    /// `talentSourceId`. The range is clamped to kept material: the start moves to the next kept instant, the end
    /// to the previous one. When cutaways overlap, the later start truncates the earlier one.
    static func mapCutaways(_ cutaways: [Cutaway], words: WordTranscript?, map: TimelineMap,
                            talentSourceId: String, format: Format) -> (kept: [RenderTimeline.Cutaway], dropped: [DroppedCutaway]) {
        var mapped: [RenderTimeline.Cutaway] = []
        var dropped: [DroppedCutaway] = []
        func drop(_ id: String, _ reason: DroppedCutaway.Reason, _ note: String) {
            dropped.append(DroppedCutaway(id: id, reason: reason, note: "cutaway \(id): \(note)"))
        }
        for c in cutaways {
            guard ["photo", "video", "motion"].contains(c.kind.rawValue) else {
                drop(c.id, .unsupportedKind, "kind \(c.kind.rawValue) is not rendered yet; skipped"); continue
            }
            guard c.placement.isRendered else {
                drop(c.id, .unsupportedPlacement, "placement \(c.placement.rawValue) is not rendered yet; skipped"); continue
            }
            guard let asset = c.asset, !asset.isEmpty else {
                drop(c.id, .missingAsset, "no asset; skipped"); continue
            }
            let range: ClosedRange<Double>
            if let manual = c.manualRange {
                guard manual.lowerBound < map.duration, manual.lowerBound >= 0 else {
                    drop(c.id, .fullyCut, "outside output"); continue
                }
                range = manual.lowerBound...min(map.duration, manual.upperBound)
            } else if let pair = anchoredWords(c, words: words) {
                guard let resolved = anchoredRange(pair.0, pair.1, sourceId: words?.source ?? talentSourceId, map: map) else {
                    drop(c.id, .fullyCut, "its range is cut from the output"); continue
                }
                range = resolved
            } else {
                guard let start = sourcePoint(c.start, isEnd: false, words: words, talent: talentSourceId),
                      let end = sourcePoint(c.end, isEnd: true, words: words, talent: talentSourceId),
                      start.source == end.source else {
                    drop(c.id, .invalidAnchor, "anchors do not resolve in the transcript; skipped"); continue
                }
                guard let resolved = outputRange(source: start.source, from: start.time, to: end.time, map: map) else {
                    drop(c.id, .fullyCut, "its range is cut from the output"); continue
                }
                range = resolved
            }
            guard range.upperBound - range.lowerBound > 1e-9 else {
                drop(c.id, .tooShort, "empty output range"); continue
            }
            let assetIn = c.params?["in"]?.doubleValue ?? 0
            var item = RenderTimeline.Cutaway(
                id: c.id, kind: c.kind.rawValue, asset: asset, outputStart: range.lowerBound, outputEnd: range.upperBound,
                assetIn: assetIn.isFinite ? max(0, assetIn) : 0, motion: c.motion == "slow-push" ? c.motion : nil,
                crop: c.kind == .motion ? nil : crop(c.params?["crop"]), lane: c.lane,
                mediaOffset: c.mediaOffset, isManual: c.manualRange != nil,
                pushDuration: c.motionRange.map { $0.upperBound - $0.lowerBound }, includeAudio: c.includeAudio,
                transform: c.transform.flatMap { $0.isValid ? $0 : nil }, fades: c.fades.flatMap { $0.isValid ? $0 : nil },
                transformKeyframes: c.transformKeyframes.map { KeyframeCurve.ordered($0) },
                camera: c.kind == .motion ? nil : c.camera.map { KeyframeCurve.ordered($0) }.flatMap { $0.isEmpty ? nil : $0 },
                highlights: c.kind == .motion ? nil : c.highlights.map { $0.filter(\.isValid) }.flatMap { $0.isEmpty ? nil : $0 })
            if let split = SplitLayout(c, format: format) {
                item.split = split
                item.placement = LayerPlacement(box: split.overlay, fit: .cover)
            }
            if let own = c.ownSize {
                item.placement.box = item.placement.box.fitting(aspect: Double(own.width) / Double(own.height), canvas: format.aspect)
            }
            item.adjust = c.kind == .motion ? nil : c.adjust
            item.videoGrade = c.videoGrade
            item.animateIn = c.animateIn.flatMap { $0.isDrawn ? $0 : nil }
            item.animateOut = c.animateOut.flatMap { $0.isDrawn ? $0 : nil }
            // Templates only: their edge is an even backdrop. An own page may be a whole picture, whose edge must not be drawn out.
            let turns = c.transform.map { $0.rotation != 0 } == true || c.transformKeyframes?.contains { $0.transform.rotation != 0 } == true
            if c.kind == .motion, item.motionInOut.isDrawn || turns, c.params?["template"] != nil, c.params?["backdrop"]?.stringValue != "none" {
                item.hasBackdrop = true
            }
            item.stabilize = c.kind == .video ? c.stabilize.flatMap { $0.isValid ? $0 : nil } : nil
            item.pivot = OverlayPivot(aspect: format.aspect)
            mapped.append(item)
        }
        // Stable by start: of two cutaways with the same start, the later array entry wins.
        let sorted = mapped.enumerated()
            .sorted { ($0.element.lane, $0.element.outputStart, $0.offset) < ($1.element.lane, $1.element.outputStart, $1.offset) }
            .map(\.element)
        var kept: [RenderTimeline.Cutaway] = []
        var nextStart = Double.infinity
        for var c in sorted.reversed() {
            if kept.last?.lane != c.lane { nextStart = .infinity }
            c.outputEnd = min(c.outputEnd, nextStart)
            guard c.duration > 1e-9 else {
                drop(c.id, .tooShort, "no duration before the next cutaway starts"); continue
            }
            nextStart = c.outputStart
            kept.append(c)
        }
        return (kept.reversed(), dropped)
    }

    /// Places of cutaways that are switched off. Each on its own, so that they neither shorten what is shown nor each other, and
    /// with room past the end of the video, which may be shorter without them.
    static func hiddenCutaways(_ cutaways: [Cutaway], words: WordTranscript?, cuts: [Cut], end: Double,
                               talentSourceId: String, format: Format) -> [RenderTimeline.Cutaway] {
        guard !cutaways.isEmpty else { return [] }
        let last = cutaways.compactMap { $0.manualRange?.upperBound }.filter(\.isFinite).max() ?? 0
        let map = TimelineMap(cuts: cuts, minimumDuration: max(end, last))
        return cutaways.flatMap { mapCutaways([$0], words: words, map: map, talentSourceId: talentSourceId, format: format).kept }
    }

    /// `params.crop` `{x, y, w, h}` as a rect (unvalidated; see `RenderTimeline.Cutaway.validCrop`), nil if absent
    /// or not four numbers.
    static func crop(_ value: JSONValue?) -> NormalizedRect? {
        guard let o = value?.objectValue, let x = o["x"]?.doubleValue, let y = o["y"]?.doubleValue,
              let w = o["w"]?.doubleValue, let h = o["h"]?.doubleValue else { return nil }
        return NormalizedRect(x: x, y: y, width: w, height: h)
    }

    static func sourcePoint(_ anchor: Anchor, isEnd: Bool, words: WordTranscript?,
                            talent: String) -> (source: String, time: Double)? {
        switch anchor {
        case .t(let t):
            return t.isFinite ? (talent, t) : nil
        case .word(let i):
            guard let words, words.words.indices.contains(i) else { return nil }
            let w = words.words[i]
            return (w.source ?? words.source ?? talent, isEnd ? w.end : w.start)
        }
    }

    /// The words a cutaway runs between, when they name their own sources (an edited-timeline transcript).
    static func anchoredWords(_ c: Cutaway, words: WordTranscript?) -> (Word, Word)? {
        guard case .word(let a) = c.start, case .word(let b) = c.end, let list = words?.words,
              list.indices.contains(a), list.indices.contains(b),
              list[a].source != nil || list[b].source != nil else { return nil }
        return (list[a], list[b])
    }

    /// Output range from one word to another that may sit in a different clip. Nil when either is cut.
    static func anchoredRange(_ first: Word, _ last: Word, sourceId: String, map: TimelineMap) -> ClosedRange<Double>? {
        guard let a = map.entryIndex(forSource: first.source ?? sourceId, time: (first.start + first.end) / 2),
              let b = map.entryIndex(forSource: last.source ?? sourceId, time: (last.start + last.end) / 2) else { return nil }
        let start = map.entries[a].output(atSource: first.start), end = map.entries[b].output(atSource: last.end)
        return start < end ? start...end : nil
    }

    /// Output range of the kept part of source range [from, to]: from the first kept instant to the end of the
    /// run of consecutive cuts that keep it. Nil when nothing is kept.
    static func outputRange(source: String, from: Double, to: Double, map: TimelineMap) -> ClosedRange<Double>? {
        var result: ClosedRange<Double>?
        // What lies over footage stays over a still in the middle of it.
        for e in map.entries where !e.isFrozen {
            let lo = max(from, e.sourceIn), hi = min(to, e.sourceOut)
            guard e.sourceId == source, hi - lo > 1e-9 else {
                if result != nil { break }
                continue
            }
            let a = e.output(atSource: lo), b = e.output(atSource: hi)
            result = (result?.lowerBound ?? a)...b
        }
        return result
    }
}
