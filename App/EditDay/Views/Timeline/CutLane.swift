import EditDayCore
import SwiftUI

struct CutLane: View {
    let model: ProjectModel
    let viewport: TimelineViewport

    var body: some View {
        let entries = model.content.map.entries
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(entries.indices, id: \.self) { i in
                let entry = entries[i]
                let target = PrecisionTarget.picture(entry.cutID)
                let x = viewport.x(at: entry.outputStart)
                let selected = model.timeline.selection.contains(target)
                let width = max(1, entry.duration * viewport.pixelsPerSecond)
                RoundedRectangle(cornerRadius: 4)
                    .fill(Lane.picture.opacity(selected ? 0.75 : i.isMultiple(of: 2) ? 0.38 : 0.26))
                    .overlay { footage(entry) }
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? Surface.accent : Lane.picture, lineWidth: 1.5))
                    .overlay(alignment: .leading) {
                        if width + min(0, x) > 45 {
                            Text(title(entry, i))
                                .font(.system(size: 10, weight: .medium)).shadow(color: Color(nsColor: .textBackgroundColor), radius: 2).lineLimit(1).padding(.leading, 10).offset(x: max(0, -x))
                        }
                    }
                    .modifier(SwitchedOff(off: model.content.timeline.segments.first { $0.cutID == entry.cutID }?.hidden == true && !model.timeline.trackState.pictureHidden))
                    .modifier(TrimHandles(timeline: model.timeline, target: target, width: width))
                    .frame(width: max(width - 0.5, 1))
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        model.timeline.click(target)
                        let t = entry.outputStart + location.x / viewport.pixelsPerSecond
                        model.timeline.seekFrame(model.timeline.frames.frame(at: t))
                    }
                    .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                        .onChanged { model.timeline.dragChanged(target, edge: nil, translation: $0.translation) }
                        .onEnded { _ in model.timeline.dragEnded() })
                    .contextMenu { ClipMenu(timeline: model.timeline, target: target) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("clip-\(entry.cutID)")
                    .accessibilityLabel(entry.isFrozen ? "Freeze frame \(i + 1)" : "Video clip \(i + 1)")
                    .accessibilityValue(selected ? "selected" : "not selected")
                    .accessibilityAddTraits(.isButton)
                    // After the clip's own element, so its keyframes stay reachable beside it.
                    .overlay(alignment: .topLeading) {
                        if selected || model.timeline.showAllKeyframes, let cut = TimelineBuilder.effectiveCuts(model.content.inputs.project).first(where: { $0.id == entry.cutID }) {
                            let grid = model.timeline.frames
                            let times = ZoomKeyframeEditing.visible(cut.zoomKeyframes ?? [], in: entry).map { entry.output(atSource: $0.sourceTime) }
                            KeyframeTimelineMarkers(times: times, start: entry.outputStart, pixelsPerSecond: viewport.pixelsPerSecond,
                                now: model.playback.time, grid: grid, dimmed: !selected, seek: {
                                    model.playback.pause()
                                    model.timeline.seekFrame(grid.frame(at: $0))
                                },
                                selectedTime: model.timeline.selectedKeyframe.flatMap { $0.kind == .zoom && $0.clipID == entry.cutID ? $0.time : nil },
                                select: { model.timeline.selectedKeyframe = KeyframeRef(kind: .zoom, clipID: entry.cutID, time: $0) },
                                move: { model.moveZoomKeyframe(cutID: entry.cutID, at: $0, to: $1) })
                        }
                    }
                    .offset(x: x)
            }
            TransitionMarks(model: model, viewport: viewport)
            DragPreview(drag: model.timeline.drag, lane: TimelineModel.pictureLane, viewport: viewport)
        }
        // Keeps a lane with a single block from merging with it, which would report the block as wide as the lane.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Track V1")
    }
}

extension CutLane {
    private func title(_ entry: TimelineMap.Entry, _ index: Int) -> String {
        let sign = entry.isFrozen ? "❄︎ " : model.timeline.isReversed(.picture(entry.cutID)) ? "◀ " : ""
        return "\(sign)\(sourceName(entry.sourceId)) • \(index + 1)"
    }

    @ViewBuilder private func footage(_ entry: TimelineMap.Entry) -> some View {
        if let url = model.content.inputs.sources[entry.sourceId] {
            TimelineFilmstrip(url: url, from: entry.shownRange.lowerBound, to: entry.shownRange.upperBound,
                cacheDirectory: model.paths.cacheDir.appendingPathComponent("posters"))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay { Lane.picture.opacity(0.30).clipShape(RoundedRectangle(cornerRadius: 4)) }
        }
        ClipRampLine(entry: entry)
    }

    /// The source's file name (e.g. `IMG_4580.MOV`), or its id when the source is unknown.
    fileprivate func sourceName(_ id: String) -> String {
        model.content.inputs.project.sources.first { $0.id == id }
            .map { URL(fileURLWithPath: $0.path).lastPathComponent } ?? id.uppercased()
    }
}

struct TrimHandles: ViewModifier {
    let timeline: TimelineModel
    let target: PrecisionTarget
    let width: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .leading) { handle(.start) }
            .overlay(alignment: .trailing) { handle(.end) }
    }

    @ViewBuilder private func handle(_ edge: PrecisionEdge) -> some View {
        if width >= 6 {
            Color.primary.opacity(timeline.selection.contains(target) ? 0.5 : 0.18)
                .frame(width: min(8, width / 3))
                .contentShape(Rectangle())
                .pointerStyle(.columnResize)
                .highPriorityGesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { timeline.dragChanged(target, edge: edge, translation: $0.translation) }
                    .onEnded { _ in timeline.dragEnded() })
        }
    }
}

struct DragPreview: View {
    let drag: TimelineDrag?
    let lane: Int
    let viewport: TimelineViewport

    var body: some View {
        if let drag {
            let ghosts = drag.ghosts(lane: lane)
            ForEach(ghosts.indices, id: \.self) { outline(ghosts[$0], snapped: drag.snapped) }
        }
    }

    private func outline(_ range: ClosedRange<Double>, snapped: Bool) -> some View {
        let x = viewport.x(at: range.lowerBound)
        let end = viewport.x(at: range.upperBound)
        return RoundedRectangle(cornerRadius: 4)
            .fill(Color.primary.opacity(0.22))
            .overlay(RoundedRectangle(cornerRadius: 4)
                .strokeBorder(snapped ? Color.mint : Color.primary, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
            .frame(width: max(1, end - x)).offset(x: x).allowsHitTesting(false)
    }
}

struct ClipMenu: View {
    let timeline: TimelineModel
    let target: PrecisionTarget

    /// The menu acts on the whole selection when the clicked item is part of it.
    private var group: Bool { timeline.selection.count > 1 && timeline.selection.contains(target) }

    var body: some View {
        if case .caption = target {} else {
            Button("Cut  ⌘X") { if !group { timeline.select(target) }; timeline.cutSelection() }.disabled(timeline.isLocked(target))
            Button("Copy  ⌘C") { if !group { timeline.select(target) }; timeline.copySelection() }
            Button("Paste at Playhead  ⌘V") { timeline.paste() }.disabled(!timeline.canPaste)
            Divider()
        }
        if case .picture(let id) = target, timeline.pictureIDs.contains(id), timeline.pictureIDs.count > 1 {
            Button("Join Selected Clips  ⌘J") { timeline.joinPictures() }
        }
        Button("Split at Playhead  ⌘B") { timeline.select(target); timeline.split() }
        if !group {
            Button("Trim Start to Playhead  ⌥[") { timeline.select(target); timeline.trim(.start) }
            Button("Trim End to Playhead  ⌥]") { timeline.select(target); timeline.trim(.end) }
        }
        if !group, case .picture(let id) = target, !timeline.isFrozen(id) {
            Button("Freeze Frame at Playhead  F") { timeline.select(target); timeline.freezeFrame() }
            Button("Hold Last Picture") { timeline.freezeFrame(.end(of: id)) }
            Menu("Speed Ramp") {
                Button("None") { timeline.setRamp(.off, ids: [id]) }.disabled(!timeline.hasRamp(id))
                Divider()
                ForEach(SpeedRampPreset.allCases, id: \.self) { preset in Button(preset.title) { timeline.setRamp(.preset(preset), ids: [id]) } }
            }
            .disabled(timeline.isLocked(target))
        }
        if case .graphic(let id) = target {
            Button("Duplicate  ⌘D") { timeline.select(target); timeline.duplicateSelection() }
            Menu("Move to Track") {
                ForEach(timeline.cutawayLanes, id: \.self) { lane in
                    Button(TimelineModel.laneName(lane)) { timeline.select(target); timeline.move(id, toLane: lane) }
                        .disabled(lane == timeline.lane(id))
                }
            }
        }
        if timeline.canReverse(target) {
            Button(timeline.isReversed(target) ? "Play Forward" : "Reverse") { timeline.reverse(group ? timeline.selection.targets : [target]) }
                .disabled(timeline.reversing || timeline.isLocked(target))
        }
        if !group, let source = timeline.blenderSource(target) {
            Button { timeline.renderAgain(source) } label: { Label("Render Again", systemImage: "arrow.clockwise") }
                .disabled(timeline.isLocked(target) || timeline.project.map { BlenderJobsModel.shared.isRendering(in: $0.directory) } ?? true)
        }
        if !group, let request = timeline.extractRequest(for: target) {
            Button { timeline.extractAudio(request) } label: { Label("Extract Audio", systemImage: "waveform") }
                .disabled(timeline.extractingAudio || timeline.isLocked(target))
            Button("Extract One Sound…") { timeline.extractRequest = request }
                .disabled(timeline.extractingAudio || timeline.isLocked(target))
        }
        if case .audio(let id) = target {
            Menu("Move to Track") {
                ForEach(0...timeline.audioRows.count, id: \.self) { row in
                    Button(row == timeline.audioRows.count ? "New Track" : "A\(row + 2)") { timeline.moveAudio(id, toRow: row) }
                        .disabled(row == timeline.audioRow(of: id))
                }
            }
        }
        Divider()
        Button(deleteTitle, role: .destructive) {
            if !group { timeline.select(target) }
            timeline.deleteSelection()
        }
    }

    private var deleteTitle: String {
        let count = group ? timeline.selection.count : 1
        let ripple: Bool = group ? !timeline.pictureIDs.isEmpty : { if case .picture = target { true } else { false } }()
        let base = ripple ? "Ripple Delete" : "Delete"
        return count > 1 ? "\(base) \(count) Items" : base
    }
}
