import AppKit
import EditDayCore
import EditDayPipeline

struct TimelineDrag: Equatable {
    let target: PrecisionTarget
    let edge: PrecisionEdge?
    let base: EditBase
    let wordsDigest: String?
    let original: ClosedRange<Double>
    var proposed: ClosedRange<Double>
    var lane: Int
    var edit: PrecisionEdit?
    var snapped = false
    /// Everything that moves together (the dragged item included); empty when it moves alone.
    var group: [DragItem] = []
}

extension TimelineModel {
    static var pictureLane: Int { -100 }
    var frames: FrameGrid { FrameGrid(fps: project?.content.timeline.fps ?? 30) }

    func range(of target: PrecisionTarget) -> ClosedRange<Double>? {
        guard let project else { return nil }
        switch target {
        case .picture(let id):
            guard let clip = project.content.map.entries.first(where: { $0.cutID == id }) else { return nil }
            return clip.outputStart...clip.outputEnd
        case .graphic(let id):
            guard let block = blocks.first(where: { $0.id == id }) else { return nil }
            return block.shown ?? block.range
        case .audio(let id):
            guard let track = project.content.inputs.project.audioMix?.tracks.first(where: { $0.id == id }),
                  track.referenceSource == nil, let duration = audioDurations[id] else { return nil }
            let start = max(0, track.offset + (track.trimIn ?? 0))
            let end = track.offset + min(duration, track.trimOut ?? duration)
            return start < end ? start...end : nil
        case .caption(let id):
            guard let caption = project.content.timeline.captions.first(where: { $0.id == id }) else { return nil }
            return caption.start...caption.end
        }
    }

    func lane(_ id: String) -> Int {
        project?.content.inputs.project.cutaways.first { $0.id == id }?.lane ?? 0
    }

    func seekFrame(_ frame: Int, precise: Bool = true) {
        guard let project else { return }
        let time = frames.seconds(min(max(frame, 0), frames.lastFrame(duration: project.content.duration)))
        project.playback.pause()
        project.playback.seek(to: time, precise: precise)
        follow(time)
    }

    func follow(_ time: Double) {
        guard let v = viewport, drag == nil, width > 0 else { return }
        let x = v.x(at: time)
        if x < 0 || x >= width { scroll(byPixels: x - width * 0.35) }
    }

    func step(_ delta: Int) {
        seekFrame(frames.frame(at: project?.playback.time ?? 0) + delta)
    }

    func picture(at t: Double) -> PrecisionTarget? {
        guard let clip = project?.content.map.entries.first(where: {
            $0.outputStart <= t + 1e-9 && t < $0.outputEnd - 1e-9
        }) else { return nil }
        return .picture(clip.cutID)
    }

    func joinPictures() {
        guard drag == nil else { return }
        guard pictureIDs.count > 1 else {
            project?.statusLine = "Command-click adjacent picture clips, then press ⌘J."
            return
        }
        let first = project?.content.map.entries.first { pictureIDs.contains($0.cutID) }?.cutID
        apply(.joinPictures(pictureIDs)) { [weak self] in self?.select(first.map(PrecisionTarget.picture)) }
    }

    func split() {
        guard let project, drag == nil else { return }
        guard !selection.targets.contains(where: isLocked) else {
            project.statusLine = "Unlock the track before editing its clips."
            return
        }
        let frame = frames.frame(at: project.playback.time)
        let t = frames.seconds(frame)
        guard let target = selected ?? picture(at: t), let range = range(of: target),
              t - range.lowerBound >= frames.seconds(1) - 1e-9,
              range.upperBound - t >= frames.seconds(1) - 1e-9 else {
            project.statusLine = "Split inside the clip with at least one frame on each side."
            return
        }
        if case .audio(let id) = target {
            editAudio(id) { track, duration, grid in
                let (left, right) = try AudioTrackEditing.split(track, frame: frame, duration: duration, grid: grid)
                return [left, right]
            }
            return
        }
        // The left half keeps its id, so it stays selected and ⌘B then ⌫ works without reselecting.
        apply(.split(target, frame)) { [weak self] in self?.select(target) }
    }

    func trim(_ edge: PrecisionEdge, by delta: Int? = nil) {
        guard let project, let selected, let range = range(of: selected) else { return }
        let original = frames.frame(at: edge == .start ? range.lowerBound : range.upperBound)
        let frame = delta.map { original + $0 } ?? frames.frame(at: project.playback.time)
        if case .audio(let id) = selected {
            editAudio(id) { track, duration, grid in
                [try AudioTrackEditing.trim(track, edge: edge, frame: frame, duration: duration, grid: grid)]
            }
            return
        }
        apply(.trim(selected, edge, frame))
    }

    /// ⌫: the whole selection as one edit (one history version, one ⌘Z).
    func deleteSelection() {
        guard let selected else { return }
        if selection.count > 1 {
            apply(.deleteMany(selection.targets)) { [weak self] in self?.selection.clear() }
        } else {
            apply(.delete(selected)) { [weak self] in self?.selected = nil }
        }
    }

    func delete(_ targets: Set<PrecisionTarget>) {
        apply(.deleteMany(targets)) { [weak self] in self?.selection.clear() }
    }

    /// The graphic ⌘D copies: the primary one, else the only graphic in the selection.
    var duplicableGraphic: String? {
        if case .graphic(let id)? = selected { return id }
        let ids = selection.targets.compactMap { if case .graphic(let id) = $0 { id } else { nil } }
        return ids.count == 1 ? ids[0] : nil
    }

    /// ⌘D: a copy right after the original (Core picks the free spot and the lane); the copy becomes the selection.
    func duplicateSelection() {
        guard let id = duplicableGraphic, let range = range(of: .graphic(id)) else { return }
        let known = Set(blocks.map(\.id))
        apply(.duplicateGraphic(id, startFrame: frames.frame(at: range.upperBound))) { [weak self] in
            guard let self, let copy = blocks.first(where: { !known.contains($0.id) }) else { return }
            select(.graphic(copy.id))
        }
    }

    /// The targets of one lane in time order, for ⇧-click ranges and ⌘A.
    func laneTargets(of target: PrecisionTarget) -> [PrecisionTarget] {
        guard let project else { return [] }
        switch target {
        case .picture:
            return project.content.map.entries.sorted { $0.outputStart < $1.outputStart }.map { .picture($0.cutID) }
        case .audio: return [target]
        case .caption:
            return project.content.timeline.captions.sorted { $0.start < $1.start }.map { .caption($0.id) }
        case .graphic(let id):
            let mine = lane(id)
            return blocks.filter { lane($0.id) == mine }
                .sorted { ($0.shown ?? $0.range).lowerBound < ($1.shown ?? $1.range).lowerBound }.map { .graphic($0.id) }
        }
    }

    /// ⇧-click: everything of the lane between the primary and this item.
    func extend(to target: PrecisionTarget) {
        NSApp?.keyWindow?.makeFirstResponder(nil)
        selection.extend(to: target, in: laneTargets(of: target))
        revealInInspector()
    }

    /// ⌘A: every item of the focused lane (the primary's lane, else the picture lane).
    func selectAllInLane() {
        guard drag == nil else { return }
        let all = laneTargets(of: selected ?? .picture(""))
        guard !all.isEmpty else { return }
        NSApp?.keyWindow?.makeFirstResponder(nil)
        selection.select(all.first)
        for target in all.dropFirst() { selection.toggle(target) }
        revealInInspector()
    }

    func transfer(_ id: String) {
        guard let range = range(of: .graphic(id)) else { return }
        apply(.moveGraphic(id, startFrame: frames.frame(at: range.lowerBound), lane: 1 - lane(id)))
    }

    /// Moves a graphic to another cutaway lane (G or V track).
    func move(_ id: String, toLane lane: Int) {
        guard !trackState.locked.contains(lane), !isLocked(.graphic(id)),
              let range = range(of: .graphic(id)), lane != self.lane(id) else { return }
        apply(.moveGraphic(id, startFrame: frames.frame(at: range.lowerBound), lane: lane))
    }

    private func apply(_ edit: PrecisionEdit, base: EditBase? = nil, after: (() -> Void)? = nil) {
        guard let project, drag == nil else { return }
        guard !selection.targets.contains(where: isLocked) else {
            project.statusLine = "Unlock the track before editing its clips."
            return
        }
        project.playback.pause()
        project.statusLine = nil
        let expected = base ?? project.base, ripple: PrecisionRipple = pullsLater ? .everything : .standard
        commit(after: after) { session throws(PipelineError) in
            try await session.applyPrecision(edit, base: expected, ripple: ripple)
        }
    }

    func snapTargets(excluding moving: Set<PrecisionTarget>) -> [Double] {
        guard let project else { return [] }
        var targets = [project.playback.time] + project.content.map.entries.filter {
            !moving.contains(.picture($0.cutID))
        }.flatMap { [$0.outputStart, $0.outputEnd] }
        targets += project.content.editing.cutaways.filter {
            !moving.contains(.graphic($0.id))
        }.flatMap { [$0.outputStart, $0.outputEnd] }
        targets += project.content.timeline.captions.filter {
            !moving.contains(.caption($0.id))
        }.flatMap { [$0.start, $0.end] }
        targets += (project.content.inputs.project.audioMix?.tracks ?? []).filter {
            !moving.contains(.audio($0.id))
        }.compactMap { range(of: .audio($0.id)) }.flatMap { [$0.lowerBound, $0.upperBound] }
        return targets
    }

    func dragChanged(_ target: PrecisionTarget, edge: PrecisionEdge?, translation: CGSize) {
        guard !deadGesture, !isLocked(target), let project else { return }
        if drag == nil {
            guard !committing, let range = range(of: target) else { deadGesture = true; return }
            project.playback.pause()
            if viewport == nil { viewport = currentViewport }
            let group = edge == nil ? dragGroup(for: target) : []
            if group.isEmpty {
                select(target)
                // A single audio clip is dragged by its own lane.
                if case .audio = target { return }
            }
            drag = TimelineDrag(target: target, edge: edge, base: project.base,
                                wordsDigest: project.content.wordsDigest, original: range, proposed: range, lane: dragLane(of: target), group: group)
            if edge != nil { beginTrimPreview(target) }
        }
        guard var d = drag, d.target == target, d.edge == edge else { return }
        let pps = currentViewport.pixelsPerSecond
        let start = d.original.lowerBound, end = d.original.upperBound
        let original = edge == .end ? end : start
        let raw = original + translation.width / pps
        var position = raw
        if snap && !NSEvent.modifierFlags.contains(.option) {
            let targets = snapTargets(excluding: d.group.isEmpty ? [target] : Set(d.group.map(\.target)))
            let tolerance = min(0.25, 7 / pps)
            position = edge == nil
                ? TimelineSnap.moveStart(raw, duration: end - start, to: targets, tolerance: tolerance)
                : TimelineSnap.snap(raw, to: targets, tolerance: tolerance)
        }
        let minimum = frames.seconds(1)
        var frame = frames.frame(at: position)
        d.snapped = raw != position
        if !d.group.isEmpty {
            d.moveGroup(toStart: frames.seconds(frame), frames: frames)
            drag = d
            return
        }
        if case .graphic(let id) = target { d.lane = lane(id) }
        if let edge {
            var low = 0.0, high = Double.infinity
            if case .picture(let id) = target, let clip = project.content.map.entries.first(where: { $0.cutID == id }),
               let source = project.content.inputs.project.sources.first(where: { $0.id == clip.sourceId }) {
                let endless = clip.isFrozen  // a still has no end to its footage
                let entries = project.content.map.entries
                let index = entries.firstIndex { $0.cutID == id } ?? 0
                // When later clips move along, only the footage limits a trim.
                low = max(pullsLater ? -.infinity : index > 0 ? entries[index - 1].outputEnd : 0, endless ? -.infinity : clip.output(atSource: 0, unclamped: true))
                high = min(!pullsLater && index + 1 < entries.count ? entries[index + 1].outputStart : .infinity,
                           endless ? .infinity : clip.output(atSource: source.duration, unclamped: true))
            }
            if edge == .start, case .graphic(let id) = target,
               let item = project.content.editing.cutaways.first(where: { $0.id == id }),
               item.kind == "video" || item.kind == "motion" {
                low = max(0, start - item.mediaOffset)
                if frames.seconds(frame) < low && low + 1e-8 >= start {
                    d.proposed = d.original
                    d.edit = nil
                    drag = d
                    return
                }
            }
            if edge == .start { high = end - minimum } else { low = start + minimum }
            frame = max(Int(ceil(low * frames.fps - 1e-8)), frame)
            if high.isFinite { frame = min(Int(floor(high * frames.fps + 1e-8)), frame) }
            let t = frames.seconds(frame)
            guard t >= low - 1e-8, t <= high + 1e-8 else { return }
            d.proposed = edge == .start ? t...end : start...t
            d.edit = frame == frames.frame(at: original) ? nil : .trim(target, edge, frame)
            showTrimPreview(target, edge: edge, at: t)
        } else if case .picture(let id) = target {
            frame = max(0, frame)
            let t = frames.seconds(frame)
            d.proposed = t...(t + end - start)
            let row = Int((translation.height / rowStride).rounded())
            let videoLane = max(-Cutaway.maxVideoTracks, min(-1, row))
            d.lane = row < 0 ? videoLane : Self.pictureLane
            if d.lane != Self.pictureLane {
                d.edit = .pictureToVideo(id, startFrame: frame, lane: d.lane)
            } else {
                d.edit = frame == frames.frame(at: start) ? nil : .movePicture(id, startFrame: frame)
            }
        } else if case .graphic(let id) = target {
            frame = max(0, frame)
            let t = frames.seconds(frame)
            d.proposed = t...(t + end - start)
            // One row per lane height (plus the 3 pt gap); rows follow the on-screen order.
            let rows = cutawayLanes
            if let from = rows.firstIndex(of: lane(id)) {
                let step = Int((translation.height / rowStride).rounded())
                let destination = from + step
                if destination >= rows.count,
                   project.content.editing.cutaways.first(where: { $0.id == id })?.kind == "video" {
                    d.lane = Self.pictureLane
                    d.edit = .videoToPicture(id, startFrame: frame)
                    drag = d
                    return
                }
                d.lane = rows[min(rows.count - 1, max(0, destination))]
            }
            d.edit = frame == frames.frame(at: original) && d.lane == lane(id)
                ? nil : .moveGraphic(id, startFrame: frame, lane: d.lane)
        }
        drag = d
    }

    func dragEnded() {
        defer { deadGesture = false }
        let d = drag
        drag = nil
        if let d, let edit = d.edit { apply(edit, base: d.base) }
        // A saved trim keeps its frame on screen until the new edit is ready.
        if !committing { project?.playback.endTrim() }
    }
}
