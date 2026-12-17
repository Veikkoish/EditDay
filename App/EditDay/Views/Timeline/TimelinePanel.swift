import AppKit
import EditDayCore
import EditDayPipeline
import SwiftUI

/// Ruler, playhead and the three lanes (cuts, cutaways, captions) under the preview.
struct TimelinePanel: View {
    @Bindable var model: ProjectModel
    /// Fixed playhead time, for snapshots.
    var still: Double?
    @State private var hoverX: Double?
    @State private var wheel = ScrollWheelMonitor()
    @State private var pinchStart: TimelineViewport?

    static let height: CGFloat = 156

    var body: some View {
        let timeline = model.timeline
        VStack(spacing: 0) {
            header
            GeometryReader { geo in
                let width = Double(geo.size.width)
                let v = timeline.viewport ?? .fitting(duration: model.content.duration, width: max(width, 1))
                VStack(alignment: .leading, spacing: 3) {
                    TimelineRuler(viewport: v)
                        .frame(height: 20)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                            model.playback.seek(to: v.time(at: value.location.x))
                        })
                    CutLane(model: model, viewport: v).frame(height: 30)
                    CutawayLane(model: model, viewport: v, acceptsDrops: still == nil).frame(height: 42)
                    CaptionStrip(model: model, viewport: v).frame(height: 24)
                }
                .overlay(alignment: .topLeading) { playhead(v, width: width) }
                .frame(width: geo.size.width, alignment: .leading)
                .clipped()
                .onAppear { timeline.width = width }
                .onChange(of: width) { _, w in timeline.width = w }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hoverX = point.x
                case .ended: hoverX = nil
                }
            }
            .simultaneousGesture(MagnifyGesture()
                .onChanged { value in
                    let start = pinchStart ?? timeline.currentViewport
                    pinchStart = start
                    let t = start.time(at: value.startLocation.x)
                    timeline.viewport = start
                    timeline.zoom(by: value.magnification, around: t)
                }
                .onEnded { _ in pinchStart = nil })
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
        .frame(height: Self.height)
        .background(Color(white: 0.10))
        .onAppear {
            guard still == nil else { return }
            wheel.install { event in
                guard let x = hoverX else { return false }
                let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
                if event.modifierFlags.contains(.option) {
                    let v = timeline.currentViewport
                    let raw = dy == 0 ? dx : dy
                    let step: Double = event.hasPreciseScrollingDeltas ? 0.01 : 0.1; timeline.zoom(by: pow(2.718281828, Double(raw) * step), around: v.time(at: x))
                } else {
                    let step: Double = event.hasPreciseScrollingDeltas ? 1 : 10
                    let delta: Double = Double(abs(dx) > abs(dy) ? dx : dy)
                    timeline.scroll(byPixels: -delta * step)
                }
                return true
            }
        }
        .onDisappear { wheel.remove() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Timeline").font(.system(size: 11, weight: .semibold))
            Text(hint).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            Button { zoom(by: 1 / 1.5) } label: { Image(systemName: "minus.magnifyingglass") }
                .keyboardShortcut("-", modifiers: .command).help("Zoom out (⌘−)")
            Button { zoom(by: 1.5) } label: { Image(systemName: "plus.magnifyingglass") }
                .keyboardShortcut("=", modifiers: .command).help("Zoom in (⌘+)")
            Button("Fit") { model.timeline.viewport = nil }.font(.system(size: 11)).help("Show the whole video")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .frame(height: 26)
    }

    private var hint: String {
        guard let drag = model.timeline.drag else { return "" }
        switch drag.target {
        case .cutaway:
            guard let p = drag.proposal else { return "no valid position" }
            let range = "words \(p.startWord)–\(p.endWord) · \(TimeLabel.format(p.output.lowerBound)) – \(TimeLabel.format(p.output.upperBound))"
            return p.clamped ? range + " · at the limit" : range
        case .cutEdge:
            func text(_ r: ClosedRange<Int>) -> String {
                model.content.transcript[r.clamped(to: 0...max(0, model.content.transcript.count - 1))]
                    .map(\.text).joined(separator: " ")
            }
            switch drag.change {
            case .remove(let r): return "Cut: \(text(r))"
            case .restore(let r): return "Restore: \(text(r))"
            case nil: return String(format: "%+.2f s", drag.deltaSeconds)
            }
        }
    }

    private func zoom(by factor: Double) {
        let timeline = model.timeline, v = timeline.currentViewport
        let t = still ?? model.playback.time
        let x = v.x(at: t)
        timeline.zoom(by: factor, around: x >= 0 && x <= timeline.width ? t : v.time(at: timeline.width / 2))
    }

    @ViewBuilder private func playhead(_ v: TimelineViewport, width: Double) -> some View {
        let x = v.x(at: still ?? model.playback.time)
        if x >= 0, x <= width {
            VStack(spacing: 0) {
                Image(systemName: "arrowtriangle.down.fill").font(.system(size: 8))
                Rectangle().frame(width: 1.5)
            }
            .foregroundStyle(Color.red)
            .frame(width: 10)
            .offset(x: x - 5)
            .allowsHitTesting(false)
        }
    }
}

/// Time ticks at a step that keeps the labels apart.
struct TimelineRuler: View {
    let viewport: TimelineViewport

    var body: some View {
        Canvas { context, size in
            let steps: [Double] = [0.1, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
            let step = steps.first { $0 * viewport.pixelsPerSecond >= 64 } ?? 600
            var t = (viewport.origin / step).rounded(.down) * step
            while t <= viewport.duration, viewport.x(at: t) <= size.width {
                let x = viewport.x(at: t)
                context.fill(Path(CGRect(x: x, y: 13, width: 1, height: 7)), with: .color(.secondary.opacity(0.6)))
                let label = step < 1 ? TimeLabel.format(t) : String(format: "%d:%02d", Int(t.rounded()) / 60, Int(t.rounded()) % 60)
                context.draw(Text(label).font(.system(size: 9).monospacedDigit()).foregroundColor(.secondary),
                             at: CGPoint(x: x + 3, y: 6), anchor: .leading)
                t += step
            }
            let end = viewport.x(at: viewport.duration)
            context.fill(Path(CGRect(x: 0, y: size.height - 1, width: min(end, size.width), height: 1)),
                         with: .color(.secondary.opacity(0.35)))
        }
    }
}

/// Local scroll-wheel monitor: `handler` returns true for events it consumed.
@MainActor
final class ScrollWheelMonitor {
    private var monitor: Any?

    func install(_ handler: @escaping @MainActor (NSEvent) -> Bool) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let handled = MainActor.assumeIsolated { handler(event) }
            return handled ? nil : event
        }
    }

    func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
