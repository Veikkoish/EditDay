import Foundation

/// A moment of the edit that a sound effect could mark.
public struct SoundEffectCue: Codable, Equatable, Sendable {
    /// Timeline seconds where the sound lands.
    public var time: Double
    public var kind: SoundEffectKind
    /// What happens there, e.g. `text "Hello" appears`.
    public var reason: String

    public init(time: Double, kind: SoundEffectKind, reason: String) { self.time = time; self.kind = kind; self.reason = reason }
}

/// Where sound effects could go, read from what is drawn. Pure; it changes nothing.
///
/// What needs the words to be understood (a riser before a reveal, a hit on a statement) is left to whoever reads them.
public enum SoundEffectCues {
    /// Closer than this, only the more telling one stays: an effect on everything is noise.
    public static let gap = 1.0
    /// A smaller zoom, or a slower one, is not a movement to be heard.
    static let zoomStep = 0.15, zoomSeconds = 1.5

    /// By whole words, so that `prototype.html` and `research.html` are not typing.
    private static func isTyping(_ name: String) -> Bool {
        name.lowercased().split { !$0.isLetter }.contains { word in
            ["type", "typed"].contains(word) || ["typing", "typewriter", "search"].contains { word.hasPrefix($0) }
        }
    }

    public static func find(in project: Project, timeline: RenderTimeline, map: TimelineMap) -> [SoundEffectCue] {
        var found: [(cue: SoundEffectCue, weight: Int)] = []
        func add(_ time: Double, _ kind: SoundEffectKind, _ weight: Int, _ reason: String) {
            guard time.isFinite, time >= 0, time < timeline.duration else { return }
            found.append((SoundEffectCue(time: time, kind: kind, reason: reason), weight))
        }
        for join in timeline.joins where join.isDrawn {
            guard let kind = join.transition?.kind, [.slide, .zoom, .whip].contains(kind) else { continue }
            add(join.time, .whoosh, 4, "\(kind.rawValue) transition")
        }
        let overlays = Dictionary(project.cutaways.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for clip in timeline.cutaways {
            guard let overlay = overlays[clip.id] else { continue }
            let name = "\"\(overlay.title.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(40))\""
            if overlay.kind == .motion {
                let template = overlay.params?["template"]?.stringValue ?? overlay.params?["html"]?.stringValue ?? ""
                if isTyping(template) || overlay.animateIn?.kind == .type {
                    add(clip.outputStart, .typing, 3, "typing in \(name)")
                } else if template == "text-card" { add(clip.outputStart, .click, 3, "text \(name) appears") } else {
                    add(clip.outputStart, .pop, 3, "graphic \(name) appears")
                }
            } else if overlay.placement == .full, (overlay.transform?.scale ?? 1) >= 1 {
                add(clip.outputStart, .shutter, 3, "cut to \(name)")
            } else { add(clip.outputStart, .pop, 3, "\(name) appears") }
            for mark in clip.highlights ?? [] where mark.shape != .spotlight {
                let time = clip.outputStart + mark.start - clip.mediaOffset
                guard time >= clip.outputStart - 1e-6, time < clip.outputEnd else { continue }
                add(time, .marker, 2, "\(mark.shape.rawValue) drawn on \(name)")
            }
        }
        for cut in TimelineBuilder.effectiveCuts(project) {
            guard let keys = cut.zoomKeyframes, let entry = map.entries.first(where: { $0.cutID == cut.id }), !entry.isFrozen else { continue }
            let ordered = ZoomKeyframe.ordered(keys)
            for (a, b) in zip(ordered, ordered.dropFirst()) where b.scale - a.scale >= zoomStep && a.interpolation != .hold {
                guard a.sourceTime >= entry.sourceIn, b.sourceTime <= entry.sourceOut else { continue }
                let from = entry.output(atSource: a.sourceTime), to = entry.output(atSource: b.sourceTime)
                if to - from <= zoomSeconds { add((from + to) / 2, .whoosh, 1, "zoom in") }
            }
        }
        let taken = (project.audioMix?.tracks ?? []).compactMap { track in track.effect.map { track.offset + $0.lands } }
        var kept: [SoundEffectCue] = []
        for (cue, _) in found.sorted(by: { $0.weight == $1.weight ? $0.cue.time < $1.cue.time : $0.weight > $1.weight })
        where !(taken + kept.map(\.time)).contains(where: { abs($0 - cue.time) < gap - 1e-6 }) { kept.append(cue) }
        return kept.sorted { $0.time < $1.time }
    }
}
