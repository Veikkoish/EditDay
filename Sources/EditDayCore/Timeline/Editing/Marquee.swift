import Foundation

/// Rubber-band selection maths for the timeline. Pure: the app supplies row geometry and each row's targets.
public enum Marquee {
    /// Horizontal pixels to scroll per animation tick near either viewport edge.
    public static func scrollStep(pointerX: Double, width: Double) -> Double {
        guard pointerX.isFinite, width.isFinite, width > 0 else { return 0 }
        let margin = min(40, width / 3)
        if pointerX < margin { return -12 * min(1, (margin - pointerX) / margin) }
        if pointerX > width - margin { return 12 * min(1, (pointerX - width + margin) / margin) }
        return 0
    }

    /// One timeline row (caption strip, a cutaway lane, the main picture row) with its targets in output time.
    public struct Row: Sendable, Equatable {
        public var targets: [(target: PrecisionTarget, range: ClosedRange<Double>)]
        /// Locked or hidden rows never get selected by a marquee.
        public var selectable: Bool
        /// Clips a marquee must not start on and never selects (audio that follows the picture).
        public var blocked: [ClosedRange<Double>]

        public init(targets: [(target: PrecisionTarget, range: ClosedRange<Double>)], selectable: Bool = true,
                    blocked: [ClosedRange<Double>] = []) {
            self.targets = targets; self.selectable = selectable; self.blocked = blocked
        }

        public static func == (l: Row, r: Row) -> Bool {
            l.selectable == r.selectable && l.blocked == r.blocked && l.targets.count == r.targets.count
                && zip(l.targets, r.targets).allSatisfy { $0.target == $1.target && $0.range == $1.range }
        }
    }

    /// Rows touched by the vertical span `y0...y1`. Row k occupies `top + k·stride ..< top + k·stride + stride - gap`.
    public static func rows(y: ClosedRange<Double>, top: Double, stride: Double, gap: Double, count: Int) -> Range<Int> {
        guard stride > 0, count > 0, y.lowerBound.isFinite, y.upperBound.isFinite else { return 0..<0 }
        var first = Int(((y.lowerBound - top) / stride).rounded(.down))
        // The gap below a row belongs to no row.
        if y.lowerBound - top - Double(first) * stride > stride - gap { first += 1 }
        let last = Int(((y.upperBound - top) / stride).rounded(.down))
        let lo = max(0, first), hi = min(count - 1, last)
        return lo <= hi ? lo..<(hi + 1) : 0..<0
    }

    /// Targets in `rows[range]` whose time range overlaps `time` (touching edges do not count).
    public static func targets(rows: [Row], range: Range<Int>, time: ClosedRange<Double>) -> [PrecisionTarget] {
        range.compactMap { rows.indices.contains($0) && rows[$0].selectable ? rows[$0] : nil }.flatMap { row in
            row.targets.filter { $0.range.upperBound > time.lowerBound && $0.range.lowerBound < time.upperBound }
                .map(\.target)
        }
    }

    /// True when a drag starting at (row, time) begins on an existing clip, so the clip's own gesture wins.
    public static func startsOnTarget(rows: [Row], row: Int, time: Double) -> Bool {
        guard rows.indices.contains(row) else { return false }
        return rows[row].targets.contains { $0.range.contains(time) } || rows[row].blocked.contains { $0.contains(time) }
    }
}

extension TimelineSelection {
    /// Marquee result: replaces the selection, or with `adding` extends `base`. The primary is the earliest target.
    public mutating func apply(marquee found: [PrecisionTarget], adding base: TimelineSelection?, order: (PrecisionTarget) -> Double) {
        var all = Set(found)
        if let base { all.formUnion(base.targets) }
        guard !all.isEmpty else { self = base ?? TimelineSelection(); return }
        var out = TimelineSelection(all.min { order($0) < order($1) })
        for t in all where !out.contains(t) { out.toggle(t) }
        // toggle moves the primary; restore the earliest.
        out.setPrimary(all.min { order($0) < order($1) })
        self = out
    }

    mutating func setPrimary(_ target: PrecisionTarget?) {
        if let target, targets.contains(target) { primary = target }
    }
}
