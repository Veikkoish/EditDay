import Foundation

/// Where one main clip follows another, and the transition there as it is drawn.
public struct ClipJoin: Equatable, Sendable, Identifiable {
    public enum Plain: Equatable, Sendable {
        /// Nothing comes before the clip.
        case first
        /// There is a gap before it.
        case gap
        /// The kind is not known to this version.
        case unknownKind
        /// Less than a frame of it fits on each side.
        case tooShort
        /// Neither clip is shown.
        case hidden
    }

    /// The clip it leads into.
    public var id: String
    /// The clip before it.
    public var from: String?
    /// Index of the clip on the timeline.
    public var index: Int
    /// Timeline second where the clip begins.
    public var time: Double
    public var transition: ClipTransition?
    /// Length as drawn, centred on `time`; 0 for a plain cut.
    public var seconds = 0.0
    /// Why the transition (if any) is not drawn, or why there can be none.
    public var plain: Plain?

    /// A transition can be put here.
    public var isJoin: Bool { plain != .first && plain != .gap }
    public var isDrawn: Bool { seconds > 0 }
}

public extension RenderTimeline {
    /// Every main clip with its transition from the one before. The one place that decides what is drawn, for the
    /// preview, the export, the app and `eday`.
    var joins: [ClipJoin] {
        ClipJoin.all(segments.map { .init(id: $0.cutID ?? "", start: $0.outputStart, end: $0.outputEnd,
                                          transition: $0.transition, hidden: $0.hidden == true) }, fps: fps)
    }
}

public extension Project {
    var clipJoins: [ClipJoin] {
        let cuts = TimelineBuilder.effectiveCuts(self).filter { $0.out > $0.in }
        return ClipJoin.all(zip(cuts, TimelineMap(cuts: cuts).entries).map {
            .init(id: $0.id, start: $1.outputStart, end: $1.outputEnd, transition: $0.transition, hidden: $0.hidden == true)
        }, fps: format.fps)
    }
}

extension ClipJoin {
    struct Clip {
        var id: String, start: Double, end: Double
        var transition: ClipTransition?
        var hidden = false
    }

    static func all(_ clips: [Clip], fps: Double) -> [ClipJoin] {
        let frame = 1 / (fps.isFinite && fps > 0 ? fps : 30)
        var joins = clips.enumerated().map { i, clip in
            var join = ClipJoin(id: clip.id, from: i > 0 ? clips[i - 1].id : nil, index: i, time: clip.start, transition: clip.transition)
            if i == 0 { join.plain = .first } else if !touch(clips[i - 1].end, clip.start) { join.plain = .gap }
            else if let transition = clip.transition {
                if !transition.kind.isKnown { join.plain = .unknownKind } else if clip.hidden && clips[i - 1].hidden { join.plain = .hidden }
            }
            return join
        }
        /// What each transition wants on each side of its join.
        let wanted = joins.map { join -> Double in
            guard join.plain == nil, let seconds = join.transition?.seconds, seconds.isFinite else { return 0 }
            return min(ClipTransition.range.upperBound, max(0, seconds)) / 2
        }
        /// A clip with a transition at both ends gives each at least half of itself, and more if the other needs less.
        func room(_ i: Int, other: Int) -> Double {
            let length = clips[i].end - clips[i].start, taken = other < wanted.count ? wanted[other] : 0
            return max(length / 2, length - taken)
        }
        for i in joins.indices where wanted[i] > 0 {
            let half = min(wanted[i], room(i - 1, other: i - 1), room(i, other: i + 1))
            if half >= frame - 1e-6 { joins[i].seconds = 2 * half } else { joins[i].plain = .tooShort }
        }
        return joins
    }

    /// As the render places clips: on a grid of 1/30,000 s, where one step apart is together.
    private static func touch(_ end: Double, _ start: Double) -> Bool {
        abs((end * 30_000).rounded() - (start * 30_000).rounded()) <= 1
    }
}

public extension Cut {
    /// The part of this clip after its first piece, when it is divided. The transition leads into the beginning only.
    func laterPiece() -> Cut {
        var piece = self
        piece.transition = nil
        return piece
    }
}

public extension Project {
    /// Changes the transitions into the clips `ids`; nil = at every join. `change` gets what is there now and returns what
    /// comes instead, nil for a plain cut. A clip that nothing comes before, or that has a gap before it, gets no new one,
    /// but one it already has can be changed and removed. Returns how many clips changed.
    @discardableResult
    mutating func changeTransitions(into ids: Set<String>?, _ change: (ClipTransition?) -> ClipTransition?) -> Int {
        let joined = Set(clipJoins.filter(\.isJoin).map(\.id))
        var all = TimelineBuilder.effectiveCuts(self), changed = 0
        for i in all.indices where ids?.contains(all[i].id) ?? true {
            guard joined.contains(all[i].id) || all[i].transition != nil else { continue }
            let next = change(all[i].transition)
            guard next != all[i].transition else { continue }
            all[i].transition = next
            changed += 1
        }
        if changed > 0 { cuts = all }
        return changed
    }
}

/// A change of some settings; the others stay, or are the kind's own.
public struct TransitionChange: Sendable, Equatable {
    public var kind: TransitionKind?
    public var seconds: Double?
    public var color: String?
    public var direction: TransitionDirection?

    public init(kind: TransitionKind? = nil, seconds: Double? = nil, color: String? = nil, direction: TransitionDirection? = nil) {
        self.kind = kind; self.seconds = seconds; self.color = color; self.direction = direction
    }

    public func applied(to old: ClipTransition?) -> ClipTransition {
        var out = old ?? ClipTransition(kind ?? .dissolve)
        if let kind, kind != out.kind {
            // A length that was never chosen follows the kind.
            if out.seconds == out.kind.defaultSeconds { out.seconds = kind.defaultSeconds }
            out.kind = kind
        }
        if let seconds { out.seconds = seconds }
        if let color { out.color = color == ClipTransition.defaultColor ? nil : color }
        if let direction { out.direction = direction == .left ? nil : direction.rawValue }
        return out
    }
}
