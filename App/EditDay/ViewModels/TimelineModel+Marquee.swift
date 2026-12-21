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
        if !audioRows.isEmpty { rows.append(Marquee.Row(targets: [])) }  // the camera sound row
        for tracks in audioRows {
            let items = tracks.compactMap { track in
                range(of: .audio(track.id)).map { (target: PrecisionTarget.audio(track.id), range: $0) }
            }
            let linked = tracks.filter { $0.referenceSource != nil }.flatMap { AudioLanes.spans($0, map: content.map) }
            rows.append(Marquee.Row(targets: items, blocked: linked))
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
            marqueeState = .active(base: flags.contains(.command) || flags.contains(.shift) ? selection : nil,
                                   anchorTime: t, anchorY: start.y)
        }
        guard case .active = marqueeState else { return }
        marqueePointer = location
        updateMarquee()
        if Marquee.scrollStep(pointerX: location.x, width: width) != 0 {
            startMarqueeScroll()
        } else {
            marqueeScrollTask?.cancel()
            marqueeScrollTask = nil
        }
    }

    private func updateMarquee() {
        guard case .active(let base, let anchorTime, let anchorY) = marqueeState,
              let location = marqueePointer else { return }
        let v = currentViewport
        let anchorX = v.x(at: anchorTime)
        marqueeRect = CGRect(x: min(anchorX, location.x), y: min(anchorY, location.y),
                             width: abs(location.x - anchorX), height: abs(location.y - anchorY))
        let endTime = v.time(at: location.x)
        let rows = marqueeRows()
        let span = Marquee.rows(y: min(anchorY, location.y)...max(anchorY, location.y), top: Self.marqueeTop,
                                stride: rowStride, gap: Self.rowGap, count: rows.count)
        let found = Marquee.targets(rows: rows, range: span, time: min(anchorTime, endTime)...max(anchorTime, endTime))
        let starts = Dictionary(uniqueKeysWithValues: rows.flatMap(\.targets).map { ($0.target, $0.range.lowerBound) })
        selection.apply(marquee: found, adding: base) { starts[$0] ?? 0 }
    }

    private func startMarqueeScroll() {
        guard marqueeScrollTask == nil else { return }
        marqueeScrollTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                guard let self, let pointer = self.marqueePointer else { return }
                let step = Marquee.scrollStep(pointerX: pointer.x, width: self.width)
                guard step != 0 else { self.marqueeScrollTask = nil; return }
                self.scroll(byPixels: step)
                self.updateMarquee()
            }
        }
    }

    func marqueeEnded() {
        let wasActive = marqueeRect != nil
        marqueeScrollTask?.cancel()
        marqueeScrollTask = nil
        marqueePointer = nil
        marqueeState = nil
        marqueeRect = nil
        if wasActive { NSApp?.keyWindow?.makeFirstResponder(nil); revealInInspector() }
    }
}

enum MarqueeState { case ignored, active(base: TimelineSelection?, anchorTime: Double, anchorY: Double) }
