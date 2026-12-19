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
    @State private var wheel = ScrollWheelMonitor()
    @State private var pinchStart: TimelineViewport?
    /// Height of the CC/G/V lanes and of the spoken-audio waveform; both are user-adjustable.
    @AppStorage("timelineTrackHeight") private var trackHeight = 30.0
    @AppStorage("timelineWaveHeight") private var waveHeight = 44.0
    @AppStorage("timelineWaveManual") private var waveManual = false
    @State private var waveDragStart: Double?

    /// Height limits from `EditorLayout`; nil = the minimum height. A still panel is fixed at `ideal`.
    var heights: EditorLayout.TimelineHeights?

    static var height: CGFloat { CGFloat(EditorLayout.timelineMinHeight) }

    var body: some View {
        let timeline = model.timeline
        VStack(spacing: 0) {
            TimelineToolbar(model: model, still: still)
            overview
            GeometryReader { area in
            let audioLaneHeight = EditorLayout.waveformHeight(available: area.size.height,
                laneCount: timeline.cutawayLanes.count, trackHeight: trackHeight, preferred: waveHeight, automatic: !waveManual)
            HStack(alignment: .top, spacing: 5) {
                labels(wave: audioLaneHeight)
                GeometryReader { geo in
                let width = Double(geo.size.width)
                let v = timeline.viewport ?? .fitting(duration: model.content.duration, width: max(width, 1))
                VStack(alignment: .leading, spacing: 3) {
                    TimelineRuler(viewport: v, frames: timeline.frames)
                        .frame(height: 20)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                            timeline.seekFrame(timeline.frames.frame(at: v.time(at: value.location.x)))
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
                        .frame(height: audioLaneHeight)
                        .background(Color.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged {
                            timeline.seekFrame(timeline.frames.frame(at: v.time(at: $0.location.x)))
                        })
                    waveResizeHandle
                    Spacer(minLength: 0)
                }
                .overlay(alignment: .topLeading) { playhead(v, width: width) }
                .coordinateSpace(name: "timelineLanes")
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
            if !audioTracks.isEmpty {
                audioScroll {
                    VStack(spacing: 3) {
                        ForEach(Array(audioTracks.enumerated()), id: \.element.id) { index, track in
                            HStack(spacing: 5) {
                                Text("A\(index + 2)").font(.caption2).frame(width: 19)
                                ImportedAudioLane(model: model, track: track, viewport: timeline.currentViewport)
                                    .overlay(alignment: .leading) {
                                        TrackLevelControl(model: model, track: track, still: still != nil).padding(.leading, 3)
                                    }
                            }
                            .frame(height: 22)
                            .contentShape(Rectangle()).onTapGesture { model.timeline.showMixer = true }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .frame(minHeight: CGFloat(EditorLayout.audioRowHeight), idealHeight: audioHeight, maxHeight: audioHeight)
            }
        }
        .frame(minHeight: limits.min, idealHeight: limits.ideal, maxHeight: limits.max)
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
        .onChange(of: model.playback.time) { _, time in timeline.follow(time) }
    }

    /// Audio rows scroll live; snapshots draw them directly (ImageRenderer cannot draw a ScrollView).
    @ViewBuilder private func audioScroll<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if still != nil { content() } else { ScrollView(.vertical) { content() } }
    }

    private var audioTracks: [ProjectAudioTrack] { model.content.inputs.project.audioMix?.tracks ?? [] }
    private var audioHeight: CGFloat {
        CGFloat(min(audioTracks.count, EditorLayout.audioRowsShown)) * CGFloat(EditorLayout.audioRowHeight)
    }

    private var limits: (min: CGFloat, ideal: CGFloat, max: CGFloat) {
        let h = heights ?? EditorLayout.timelineHeights(window: 1000, audioRows: audioTracks.count)
        if still != nil { return (CGFloat(h.ideal), CGFloat(h.ideal), CGFloat(h.ideal)) }
        return (CGFloat(h.min), CGFloat(h.ideal), CGFloat(h.max))
    }

    private func labels(wave: Double) -> some View {
        VStack(spacing: 3) {
            Button { model.timeline.addVideoTrack() } label: { Image(systemName: "plus.square") }
                .buttonStyle(.plain).frame(height: 20).help("Add a video track")
            Text("CC").frame(height: trackHeight).foregroundStyle(.yellow)
            ForEach(model.timeline.cutawayLanes, id: \.self) { lane in
                Text(TimelineModel.laneName(lane)).frame(height: trackHeight)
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
                        if lane < 0 && lane == -model.timeline.addedVideoTracks {
                            Button("Remove Empty Track") { model.timeline.removeEmptyTrack() }
                                .disabled(model.content.inputs.project.cutaways.contains { $0.lane == lane })
                        }
                    }
                    .foregroundStyle(lane < 0 ? Color.indigo : .secondary)
                    .help(lane == 1 ? "Front graphics" : lane == 0 ? "Back graphics" : "Video track")
            }
            Text("V1").frame(height: trackHeight).foregroundStyle(Color.accentColor)
            Image(systemName: "waveform").frame(height: wave).foregroundStyle(.teal).help("Audio linked to picture")
            Spacer(minLength: 0)
        }
        .contextMenu {
            Button("Add Video Track") { model.timeline.addVideoTrack() }
            Divider()
            Picker("Track Height", selection: $trackHeight) {
                Text("Small").tag(24.0); Text("Medium").tag(30.0); Text("Large").tag(40.0)
            }
            Picker("Audio Height", selection: Binding(get: { waveHeight }, set: { waveHeight = $0; waveManual = true })) {
                Text("Small").tag(28.0); Text("Medium").tag(44.0); Text("Large").tag(80.0)
            }
        }
        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
        .frame(width: 19)
    }

    /// Drag to resize the waveform lane; double-click resets it.
    private var waveResizeHandle: some View {
        Capsule().fill(.white.opacity(0.18)).frame(width: 36, height: 3)
            .frame(maxWidth: .infinity, minHeight: 8)
            .contentShape(Rectangle())
            .onHover { if $0 { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = waveDragStart ?? waveHeight
                    waveDragStart = start
                    waveManual = true
                    waveHeight = min(160, max(24, start + value.translation.height))
                }
                .onEnded { _ in waveDragStart = nil })
            .onTapGesture(count: 2) { waveHeight = 44; waveManual = false }
            .help("Drag to resize the audio lane")
    }

    private var overview: some View {
        let timeline = model.timeline
        let v = timeline.currentViewport
        let total = max(0.001, model.content.duration)
        return GeometryReader { geo in
            let scale = geo.size.width / total
            let width = timeline.viewport == nil ? geo.size.width : min(geo.size.width, timeline.width / v.pixelsPerSecond * scale)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.08))
                Capsule().fill(Color.accentColor.opacity(0.45)).frame(width: max(width, 3)).offset(x: v.origin * scale)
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
                while frames.seconds(frame) <= viewport.duration, viewport.x(at: frames.seconds(frame)) < size.width {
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
                    if targeted { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false) }
                }
        } else {
            content
        }
    }
}
