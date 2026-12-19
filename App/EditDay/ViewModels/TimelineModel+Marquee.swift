import AppKit
import EditDayCore
import SwiftUI

/// Rubber-band selection: drag on empty timeline space to select every unlocked clip, caption or overlay the
/// rectangle touches. ⌘ or ⇧ at the start adds to the current selection.
extension TimelineModel {
    /// Distance from the top of the lane stack to the first row (ruler 20 + spacing 3).
    static let marqueeTop = 23.0
    static let rowGap = 3.0

    /// Rows in on-screen order: captions, cutaway lanes, main picture row.
    func marqueeRows() -> [Marquee.Row] {
        guard let project else { return [] }
        let content = project.content
        var rows = [Marquee.Row(targets: content.timeline.captions.map { (.caption($0.id), $0.start...max($0.start, $0.end)) })]
        for lane in cutawayLanes {
            let usable = !trackState.locked.contains(lane) && !trackState.hidden.contains(lane)
            let items = blocks.filter { self.lane($0.id) == lane }.map {
                (PrecisionTarget.graphic($0.id), ($0.shown ?? $0.range))
            }
            rows.append(Marquee.Row(targets: items, selectable: usable))
        }
        rows.append(Marquee.Row(targets: content.map.entries.map { (.picture($0.cutID), $0.outputStart...$0.outputEnd) }))
        for track in content.inputs.project.audioMix?.tracks ?? [] {
            let target = PrecisionTarget.audio(track.id)
            let items = range(of: target).map { [(target, $0)] } ?? []
            rows.append(Marquee.Row(targets: items))
        }
        return rows
    }

    func marqueeChanged(start: CGPoint, location: CGPoint, viewport v: TimelineViewport) {
        let rows = marqueeRows()
        if marqueeState == nil {
            let row = Int(((start.y - Self.marqueeTop) / rowStride).rounded(.down))
            let inGap = (start.y - Self.marqueeTop) - Double(row) * rowStride > rowStride - Self.rowGap
            let t = v.origin + start.x / v.pixelsPerSecond
            if drag != nil || start.y < Self.marqueeTop || row >= rows.count || inGap
                || Marquee.startsOnTarget(rows: rows, row: row, time: t) {
                marqueeState = .ignored
                return
            }
            let flags = NSEvent.modifierFlags
            marqueeState = .active(base: flags.contains(.command) || flags.contains(.shift) ? selection : nil)
        }
        guard case .active(let base) = marqueeState else { return }
        marqueeRect = CGRect(x: min(start.x, location.x), y: min(start.y, location.y),
                             width: abs(location.x - start.x), height: abs(location.y - start.y))
        let t0 = v.origin + min(start.x, location.x) / v.pixelsPerSecond
        let t1 = v.origin + max(start.x, location.x) / v.pixelsPerSecond
        let span = Marquee.rows(y: min(start.y, location.y)...max(start.y, location.y), top: Self.marqueeTop,
                                stride: rowStride, gap: Self.rowGap, count: rows.count)
        let found = Marquee.targets(rows: rows, range: span, time: t0...t1)
        let starts = Dictionary(uniqueKeysWithValues: rows.flatMap(\.targets).map { ($0.target, $0.range.lowerBound) })
        selection.apply(marquee: found, adding: base) { starts[$0] ?? 0 }
    }

    func marqueeEnded() {
        let wasActive = marqueeRect != nil
        marqueeState = nil
        marqueeRect = nil
        if wasActive { NSApp?.keyWindow?.makeFirstResponder(nil); revealInInspector() }
    }
}

enum MarqueeState { case ignored, active(base: TimelineSelection?) }
