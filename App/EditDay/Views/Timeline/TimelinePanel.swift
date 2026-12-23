import AppKit
import EditDayCore
import EditDayPipeline
import SwiftUI

/// One viewport for the ruler, picture, linked sound, graphics and caption layers.
struct TimelinePanel: View {
    @Bindable var model: ProjectModel
    /// Fixed playhead time, for snapshots.
    var still: Double?
    @State private var hoverX: Double?
    @State private var rulerScrubFrame: Int?
    @State private var wheel = ScrollWheelMonitor()
    @State private var pinchStart: TimelineViewport?
    @State private var verticalOverflow = false
    /// Height limits from `EditorLayout`; nil = the minimum height. A still panel is fixed at `ideal`.
    var heights: EditorLayout.TimelineHeights?

    static var height: CGFloat { CGFloat(EditorLayout.timelineMinHeight) }

    var body: some View {
        let timeline = model.timeline
        VStack(spacing: 0) {
            TimelineToolbar(model: model, still: still)
            overview
            GeometryReader { area in
            let count = timeline.cutawayLanes.count + 3 + timeline.audioRows.count
            let trackHeight = EditorLayout.equalTrackHeight(available: area.size.height, count: count)
            let contentHeight = max(area.size.height, 20 + Double(count) * trackHeight + Double(count + 1) * 3)
            laneScroll {
            HStack(alignment: .top, spacing: 5) {
                labels(trackHeight: trackHeight)
                GeometryReader { geo in
                let width = Double(geo.size.width)
                let v = timeline.viewport ?? .fitting(duration: model.content.duration, width: max(width * 0.85, 1))
                VStack(alignment: .leading, spacing: 3) {
                    TimelineRuler(viewport: v, frames: timeline.frames)
                        .frame(height: 20)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                            let frame = timeline.frames.frame(at: v.time(at: value.location.x))
                            rulerScrubFrame = frame
                            timeline.seekFrame(frame, precise: false)
                        }.onEnded { value in
                            let frame = rulerScrubFrame ?? timeline.frames.frame(at: v.time(at: value.location.x))
                            rulerScrubFrame = nil
                            timeline.seekFrame(frame)
                        })
                    CaptionStrip(model: model, viewport: v).frame(height: trackHeight)
                    ForEach(timeline.cutawayLanes, id: \.self) { lane in
                        CutawayLane(model: model, viewport: v, lane: lane, acceptsDrops: still == nil && !timeline.trackState.locked.contains(lane)).frame(height: trackHeight)
                            .allowsHitTesting(!timeline.trackState.locked.contains(lane))
                            .opacity(timeline.trackState.hidden.contains(lane) ? 0.35 : 1)
                            .modifier(LaneDrop(enabled: still == nil && !timeline.trackState.locked.contains(lane)) { urls, x in
                                guard let file = urls.first(where: \.isFileURL) else { return false }
                                timeline.addDropped(file, at: v.time(at: x), lane: lane)
                                return true
                            })
                    }
                    CutLane(model: model, viewport: v).frame(height: trackHeight)
                        .modifier(LaneDrop(enabled: still == nil) { urls, x in
                            guard let file = urls.first(where: \.isFileURL) else { return false }
                            timeline.insertPicture(file, at: v.time(at: x))
                            return true
                        })
                    LinkedWaveformView(timeline: model.content.timeline, projectDir: model.directory, viewport: v)
                        .frame(height: trackHeight)
                        .background(Lane.audio.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged {
                            timeline.seekFrame(timeline.frames.frame(at: v.time(at: $0.location.x)))
                        })
                    ForEach(Array(timeline.audioRows.enumerated()), id: \.offset) { row, tracks in
                        ZStack {
                            Lane.audio.opacity(0.06)
                            ForEach(tracks) { ImportedAudioLane(model: model, track: $0, viewport: v, row: row) }
                        }
                        .frame(height: trackHeight)
                        .zIndex(timeline.draggedAudio.map { id in tracks.contains { $0.id == id } } == true ? 1 : 0)
                    }
                    Spacer(minLength: 0)
                }
                .overlay(alignment: .topLeading) { playhead(v, width: width) }
                .coordinateSpace(name: "timelineLanes")
                .overlay(alignment: .topLeading) {
                    if let r = timeline.marqueeRect {
                        Rectangle().fill(Surface.accent.opacity(0.15))
                            .overlay(Rectangle().stroke(Surface.accent, lineWidth: 1))
                            .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                            .allowsHitTesting(false)
                    }
                }
                .simultaneousGesture(still == nil ? DragGesture(minimumDistance: 4, coordinateSpace: .named("timelineLanes"))
                    .onChanged { timeline.marqueeChanged(start: $0.startLocation, location: $0.location, viewport: v) }
                    .onEnded { _ in timeline.marqueeEnded() } : nil)
                .onDisappear { timeline.marqueeEnded() }
                .modifier(LaneDrop(enabled: still == nil) { urls, x in
                    guard let file = urls.first(where: \.isFileURL) else { return false }
                    timeline.addDropped(file, at: v.time(at: x), lane: 0)
                    return true
                })
                .frame(width: geo.size.width, alignment: .leading)
                .clipped().contentShape(Rectangle())
                .onAppear { timeline.width = width }
                .onChange(of: width) { _, w in timeline.width = w }
            }
            .frame(height: contentHeight)
            }
            .onAppear { timeline.rowStride = trackHeight + 3 }
            .onChange(of: trackHeight) { _, height in timeline.rowStride = height + 3 }
            .onChange(of: contentHeight > area.size.height + 1, initial: true) { _, overflow in
                verticalOverflow = overflow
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
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            }
        }
        .frame(minHeight: limits.min, idealHeight: limits.ideal, maxHeight: limits.max)
        .background(Surface.canvas)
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
                    if verticalOverflow, abs(dy) > abs(dx), !event.modifierFlags.contains(.shift) {
                        return false
                    }
                    let step: Double = event.hasPreciseScrollingDeltas ? 1 : 10
                    let delta: Double = Double(abs(dx) > abs(dy) ? dx : dy)
                    timeline.scroll(byPixels: -delta * step)
                }
                return true
            }
        }
        .onDisappear { wheel.remove() }
        .sheet(item: Bindable(timeline).extractRequest) { ExtractAudioSheet(timeline: timeline, request: $0) }
        .onChange(of: model.playback.time) { _, time in timeline.follow(time) }
    }

    @ViewBuilder private func laneScroll<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if still != nil { content() } else { ScrollView(.vertical) { content() } }
    }

    private var limits: (min: CGFloat, ideal: CGFloat, max: CGFloat) {
        let h = heights ?? EditorLayout.timelineHeights(window: 1000, audioRows: model.timeline.audioRows.count)
        if still != nil { return (CGFloat(h.ideal), CGFloat(h.ideal), CGFloat(h.ideal)) }
        return (CGFloat(h.min), CGFloat(h.ideal), CGFloat(h.max))
    }

    private func labels(trackHeight: Double) -> some View {
        VStack(spacing: 3) {
            Button { model.timeline.addVideoTrack() } label: { Image(systemName: "plus.square") }
                .buttonStyle(.plain).frame(height: 20).help("Add a video track")
            Text("CC").frame(height: trackHeight).foregroundStyle(Lane.caption)
            ForEach(model.timeline.cutawayLanes, id: \.self) { lane in
                Text(TimelineModel.laneName(lane)).frame(maxWidth: .infinity).frame(height: trackHeight).contentShape(Rectangle())
                    .foregroundStyle(model.timeline.trackState.locked.contains(lane) ? Color.orange : Color.secondary)
                    .contextMenu {
                        Button("Paste Overlays Here") { model.timeline.pasteOverlays(lane: lane) }
                            .disabled(!model.timeline.canPasteOverlays || model.timeline.trackState.locked.contains(lane))
                        Divider()
                        Button(model.timeline.trackState.locked.contains(lane) ? "Unlock Track" : "Lock Track") {
                            model.timeline.toggleTrackLock(lane)
                        }
                        Button(model.timeline.trackState.hidden.contains(lane) ? "Show Track" : "Hide Track") {
                            model.timeline.toggleTrackHidden(lane)
                        }
                        if lane < 0 {
                            Button(model.timeline.trackState.muted.contains(lane) ? "Unmute Track" : "Mute Track") {
                                model.timeline.toggleTrackMuted(lane)
                            }
                        }
                        Divider()
                        Button("Delete Track", role: .destructive) { model.timeline.deleteTrack(lane) }
                            .disabled(model.timeline.trackState.locked.contains(lane))
                    }
                    .foregroundStyle(lane < 0 ? Lane.video : .secondary)
                    .help(lane == 1 ? "Front graphics" : lane == 0 ? "Back graphics" : "Video track")
            }
            Text("V1").frame(height: trackHeight).foregroundStyle(Lane.picture)
            Image(systemName: "waveform").frame(height: trackHeight).foregroundStyle(Lane.audio).help("Audio linked to picture")
            ForEach(Array(model.timeline.audioRows.enumerated()), id: \.offset) { row, _ in
                Text("A\(row + 2)").frame(maxWidth: .infinity).frame(height: trackHeight).contentShape(Rectangle())
                    .contextMenu {
                        Button("Delete Track", role: .destructive) { model.timeline.deleteAudioRow(row) }
                    }
                    .help("Audio track. Right-click to delete it.")
            }
            Spacer(minLength: 0)
        }
        .contextMenu {
            Button("Add Video Track") { model.timeline.addVideoTrack() }
            if !model.timeline.trackState.closedGraphics.isEmpty {
                Button("Show Graphics Tracks") { model.timeline.showGraphicsTracks() }
            }
        }
        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
        .frame(width: 19)
    }

    private var overview: some View {
        let timeline = model.timeline
        let v = timeline.currentViewport
        let total = max(0.001, model.content.duration)
        return GeometryReader { geo in
            let scale = geo.size.width / total
            let width = timeline.viewport == nil ? geo.size.width : min(geo.size.width, timeline.width / v.pixelsPerSecond * scale)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule().fill(Surface.accent.opacity(0.45)).frame(width: max(width, 3)).offset(x: v.origin * scale)
                Rectangle().fill(.red).frame(width: 2).offset(x: (still ?? model.playback.time) * scale)
            }
            .frame(height: 7).frame(maxHeight: .infinity).clipped().contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged {
                if timeline.viewport == nil {
                    timeline.seekFrame(timeline.frames.frame(at: $0.location.x / scale))
                } else {
                    let current = timeline.currentViewport
                    timeline.scroll(byPixels: current.x(at: $0.location.x / scale) - timeline.width / 2)
                }
            })
            .help("Full video • drag to navigate")
        }
        .frame(height: 14).padding(.leading, 34).padding(.trailing, 10)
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
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("timelineLanes"))
                .onChanged { value in
                    model.timeline.seekFrame(model.timeline.frames.frame(at: v.time(at: value.location.x)))
                })
            .offset(x: x - 5)
            .allowsHitTesting(still == nil)
        }
    }
}

/// Time ticks at a step that keeps the labels apart.
struct TimelineRuler: View {
    let viewport: TimelineViewport
    let frames: FrameGrid

    var body: some View {
        Canvas { context, size in
            let frameWidth = viewport.pixelsPerSecond / frames.fps
            if frameWidth >= 7 {
                let every = max(1, Int(ceil(52 / frameWidth)))
                var frame = max(0, frames.frame(at: viewport.origin) - 1)
                while viewport.x(at: frames.seconds(frame)) < size.width {
                    let x = viewport.x(at: frames.seconds(frame))
                    let major = frame.isMultiple(of: every)
                    context.fill(Path(CGRect(x: x, y: major ? 11 : 16, width: 1, height: major ? 9 : 4)),
                                 with: .color(.secondary.opacity(0.65)))
                    if major {
                        context.draw(Text("F \(frame)").font(.system(size: 9).monospacedDigit()).foregroundColor(.secondary),
                                     at: CGPoint(x: x + 2, y: 6), anchor: .leading)
                    }
                    frame += 1
                }
                return
            }
            let steps: [Double] = [0.1, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
            let step = steps.first { $0 * viewport.pixelsPerSecond >= 64 } ?? 600
            var t = (viewport.origin / step).rounded(.down) * step
            while viewport.x(at: t) <= size.width {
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

/// File drops on the lanes. Skipped in snapshots, where ImageRenderer paints a drop target as a placeholder.
struct LaneDrop: ViewModifier {
    let enabled: Bool
    let drop: ([URL], Double) -> Bool
    @State private var targeted = false

    func body(content: Content) -> some View {
        if enabled {
            content.dropDestination(for: URL.self) { urls, location in drop(urls, location.x) }
                isTargeted: { targeted = $0 }
                .overlay {
                    if targeted { RoundedRectangle(cornerRadius: 5).strokeBorder(Surface.accent, lineWidth: 2).allowsHitTesting(false) }
                }
        } else {
            content
        }
    }
}
