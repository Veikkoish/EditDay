import Foundation

/// Reads the rules out of a finished video. What only happened once or twice, or could be read two ways, is left out.
public enum StyleReader {
    /// `timeline` is the project as drawn. `captions` is its look for 9:16, nil when it shows none. `silences` are in source time, per source.
    public static func parts(of project: Project, timeline: RenderTimeline, words: WordTranscript?,
                             silences: [String: [ClosedRange<Double>]] = [:], captions: CaptionDefault?) -> StyleParts {
        var out = StyleParts()
        out.pacing = words.flatMap { pacing(cuts: TimelineBuilder.effectiveCuts(project), words: $0, silences: silences) }
        let format = StyleFormat(project.format)
        out.format = format.shape == nil && format.fps == nil ? nil : format
        out.framing = framing(project, timeline)
        out.transitions = transitions(project.clipJoins)
        out.captions = captions
        out.overlays = overlays(project.cutaways.filter { $0.hidden != true })
        out.color = project.grade.flatMap { $0.isIdentity && $0.extras.isEmpty ? nil : $0 }
        let ducks = (project.audioMix?.tracks ?? []).filter(\.ducks).compactMap(\.duck).filter(\.isValid)
        let audio = StyleAudio(mix: project.audioMix ?? ProjectAudio(), duck: middle(ducks.map(\.by)).map { AudioDuck(by: $0) })
        out.audio = audio.isEmpty ? nil : audio
        return out
    }

    // MARK: - Pacing

    /// Fewer places than this where something was cut out say nothing about a habit.
    static let fewestCuts = 3

    /// How much is left around the cuts, and which pauses were left in, in the words `Roughcut` cuts by.
    static func pacing(cuts: [Cut], words: WordTranscript, silences: [String: [ClosedRange<Double>]] = [:]) -> StylePacing? {
        var bySource: [String: [Word]] = [:]
        let first = cuts.first?.source ?? ""
        for word in words.words where !TimelineBuilder.isPunctuationOnly(word.text) { bySource[word.source ?? words.source ?? first, default: []].append(word) }
        for source in bySource.keys { bySource[source]?.sort { $0.start < $1.start } }

        var before: [Double] = [], after: [Double] = [], removed: [Double] = [], left: [Double] = [], lengths: [Double] = []
        /// The words of each clip, by their place in the recording.
        let clips = cuts.map { cut -> (cut: Cut, words: Range<Int>?) in
            let all = bySource[cut.source] ?? []
            let inside = all.indices.filter { let m = (all[$0].start + all[$0].end) / 2; return m >= cut.in && m <= cut.out }
            guard cut.freeze == nil, let a = inside.first, let b = inside.last else { return (cut, nil) }
            return (cut, a..<(b + 1))
        }
        for (cut, spoken) in clips {
            guard let spoken, let all = bySource[cut.source] else { continue }
            lengths.append(cut.pace.length(from: cut.in, to: cut.out))
            for i in spoken.dropFirst() { left.append(max(0, all[i].start - all[i - 1].end)) }
        }
        for (a, b) in zip(clips, clips.dropFirst()) {
            guard let left = a.words, let right = b.words, a.cut.source == b.cut.source, let all = bySource[a.cut.source],
                  b.cut.in - a.cut.out > 0.05, right.lowerBound >= left.upperBound else { continue }
            let quiet = silences[a.cut.source] ?? [], last = left.upperBound - 1, next = right.lowerBound
            // Word times can be a little off; a rough cut follows the sound, so this does too.
            let end = Roughcut.speechEnd(all[last].end, after: all[last].start, before: all[last + 1].start, silences: quiet)
            let start = Roughcut.speechStart(all[next].start, after: all[next - 1].end,
                                             before: next + 1 < all.count ? all[next + 1].start : all[next].end, silences: quiet)
            after.append(min(StylePacing.edge.upperBound, max(0, a.cut.out - end)))
            before.append(min(StylePacing.edge.upperBound, max(0, start - b.cut.in)))
            if next == last + 1 { removed.append(all[next].start - all[last].end) }
        }
        guard before.count >= fewestCuts, let head = middle(before), let tail = middle(after) else { return nil }
        func rounded(_ v: Double, _ range: ClosedRange<Double>) -> Double { min(range.upperBound, max(range.lowerBound, (v * 100).rounded() / 100)) }
        let head2 = rounded(head, StylePacing.edge), tail2 = rounded(tail, StylePacing.edge)
        let pause = longestPause(left: left, removed: removed) ?? max(RoughcutOptions.default.maxGap, head2 + tail2)
        return StylePacing(before: head2, after: tail2, longestPause: rounded(max(pause, head2 + tail2), StylePacing.pause),
                           clipSeconds: middle(lengths).map { ($0 * 10).rounded() / 10 })
    }

    /// The length that best tells the pauses that were left in from those that were cut; one long pause kept on purpose does not move it.
    static func longestPause(left: [Double], removed: [Double]) -> Double? {
        guard !removed.isEmpty else { return left.max() }
        let left = left.filter { $0 > 0.05 }.sorted(), removed = removed.sorted()
        var best: (pause: Double, wrong: Int)?
        for pause in left {
            let wrong = left.count { $0 > pause } + removed.count { $0 <= pause }
            if wrong <= best?.wrong ?? .max { best = (pause, wrong) }
        }
        guard let best, best.wrong < removed.count else { return removed.first.map { min(RoughcutOptions.default.maxGap, $0 * 0.9) } }
        return best.pause + 0.005
    }

    // MARK: - Picture

    static func framing(_ project: Project, _ timeline: RenderTimeline) -> StyleFraming? {
        let cuts = TimelineBuilder.effectiveCuts(project).filter { $0.freeze == nil && $0.hidden != true }
        guard !cuts.isEmpty else { return nil }
        var out = StyleFraming()
        func share(_ some: (Cut) -> Bool, of all: [Cut]) -> Double {
            let whole = all.reduce(0) { $0 + $1.out - $1.in }
            return whole > 0 ? all.filter(some).reduce(0) { $0 + $1.out - $1.in } / whole : 0
        }
        // Footage in the shape of the video leaves nothing to choose.
        let aspects = Dictionary(project.sources.compactMap { s in s.display.map { (s.id, Double($0.width) / Double(max(1, $0.height))) } }, uniquingKeysWith: { a, _ in a })
        let open = cuts.filter { cut in aspects[cut.source].map { abs($0 / project.format.aspect - 1) > 0.02 } ?? (cut.crop != nil) }
        if share({ $0.crop?.followsFace == true }, of: open) >= 0.6 { out.picture = StyleFraming.face }
        else if share({ $0.crop?.fits == true }, of: open) >= 0.6 {
            out.picture = StyleFraming.fit
            let around = open.filter { $0.crop?.fits == true }.compactMap(\.backdrop).filter { $0.blur != nil }
            if 2 * around.count >= open.count, let strength = middle(around.map(\.strength)) { out.backdrop = ClipBackdrop(strength: strength) }
        } else if !open.isEmpty, share({ $0.crop?.followsFace != true && $0.crop?.fits != true }, of: open) >= 0.6 { out.picture = StyleFraming.middle }

        let scales = cuts.compactMap { $0.transform?.scale }.filter { $0 != 1 }
        if scales.count >= 2, Double(scales.count) >= 0.6 * Double(cuts.count), let scale = middle(scales),
           scales.allSatisfy({ abs($0 - scale) < 0.05 }) { out.scale = scale }

        let closer = cuts.compactMap { $0.punchIn?.scale }, jumps = timeline.jumpCuts.count
        if closer.count >= 2 || (closer.count == 1 && cuts.count <= 3) {
            out.punchIn = Double(closer.count) >= 0.8 * Double(cuts.count) ? StyleFraming.all : StyleFraming.alternate
            out.punchInScale = middle(closer).map { ($0 * 100).rounded() / 100 }
        } else if closer.isEmpty, jumps >= fewestCuts { out.punchIn = StyleFraming.none }
        return out == StyleFraming() ? nil : out
    }

    static func transitions(_ joins: [ClipJoin]) -> StyleTransitions? {
        let joins = joins.filter(\.isJoin), used = joins.compactMap(\.transition).filter(\.kind.isKnown)
        guard joins.count >= 2 else { return nil }
        guard !used.isEmpty else { return StyleTransitions(every: 0) }
        // One at a special moment is no habit.
        guard Double(used.count) >= 0.12 * Double(joins.count), used.count > 1 || joins.count <= 3 else { return nil }
        let kinds = Dictionary(grouping: used, by: \.kind.rawValue).values.sorted { ($0.count, $1[0].kind.rawValue) > ($1.count, $0[0].kind.rawValue) }
        guard let kind = kinds.first, var typical = kind.last, let seconds = middle(kind.map(\.seconds)) else { return nil }
        typical.seconds = seconds
        // Counted where it is regular; else as often as they are.
        let places = joins.indices.filter { joins[$0].transition?.kind.isKnown == true }.map { $0 + 1 }
        let steps = Set(zip(places, [0] + places).map { $0 - $1 })
        let every = steps.count == 1 ? Double(steps.first ?? 1) : (Double(joins.count) / Double(used.count)).rounded()
        return StyleTransitions(every: max(1, Int(every)), transition: typical)
    }

    static func overlays(_ items: [Cutaway]) -> StyleOverlays? {
        guard items.count >= 2 else { return nil }
        func usual(_ end: OverlayEnd) -> OverlayAnimation? {
            let all = items.compactMap { $0[animation: end] }.filter(\.isDrawn)
            let kinds = Dictionary(grouping: all) { "\($0.kind.rawValue) \($0.way(end).rawValue)" }.sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }
            guard let group = kinds.first?.value, 2 * group.count >= items.count, var typical = group.last, let seconds = middle(group.map(\.seconds)) else { return nil }
            typical.seconds = seconds
            return typical
        }
        func fade(_ side: KeyPath<ClipFades, Double>) -> Double {
            let all = items.compactMap(\.fades).filter(\.isValid).map { $0[keyPath: side] }.filter { $0 > 0 }
            return 2 * all.count >= items.count ? middle(all) ?? 0 : 0
        }
        let fades = ClipFades(fadeIn: fade(\.fadeIn), fadeOut: fade(\.fadeOut))
        let out = StyleOverlays(animateIn: usual(.in), animateOut: usual(.out), fades: fades == ClipFades() ? nil : fades)
        return out == StyleOverlays() ? nil : out
    }

    /// The one in the middle; nil for none.
    static func middle(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.sorted()[values.count / 2]
    }
}
