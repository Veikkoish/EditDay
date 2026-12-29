import Foundation

extension PrecisionPicture {
    /// Move a picture without changing any other track's output coordinates.
    public static func move(_ id: String, frame: Int, project: inout Project, timeline: RenderTimeline) throws {
        var cuts = TimelineBuilder.effectiveCuts(project)
        let map = TimelineMap(cuts: cuts, minimumDuration: project.timelineEnd ?? 0)
        let grid = FrameGrid(fps: project.format.fps)
        guard let i = cuts.firstIndex(where: { $0.id == id }) else { throw Failure("Picture no longer available.") }
        let entry = map.entries[i]
        let start = max(0, grid.seconds(frame)), end = start + entry.duration
        guard !map.entries.contains(where: {
            $0.cutID != id && start < $0.outputEnd - 1e-9 && end > $0.outputStart + 1e-9
        }) else { throw Failure("Another picture occupies that time.") }
        for n in cuts.indices { cuts[n].outputStart = map.entries[n].outputStart }
        cuts[i].outputStart = start
        pinOverlays(&project, to: timeline)
        project.cuts = cuts.sorted { ($0.outputStart ?? 0) < ($1.outputStart ?? 0) }
        project.timelineEnd = map.duration
    }

    public static func toVideo(_ id: String, frame: Int, lane: Int, project: inout Project, timeline: RenderTimeline) throws {
        var cuts = TimelineBuilder.effectiveCuts(project)
        let map = TimelineMap(cuts: cuts, minimumDuration: project.timelineEnd ?? 0)
        let grid = FrameGrid(fps: project.format.fps)
        guard lane < 0, lane >= -Cutaway.maxVideoTracks,
              let i = cuts.firstIndex(where: { $0.id == id }),
              let source = project.sources.first(where: { $0.id == cuts[i].source }) else {
            throw Failure("Choose a video track and an available picture.")
        }
        let cut = cuts[i], start = max(0, grid.seconds(frame)), end = start + cut.out - cut.in
        guard cut.freeze == nil else { throw Failure("A freeze frame stays on V1.") }
        guard cut.pace.isNormal else {
            throw Failure("Video tracks play at normal speed. Set this clip's speed to 1× before moving it.")
        }
        guard cut.crop == nil || (cut.crop?.mode == "center" && cut.crop?.params == nil && cut.crop?.extras.isEmpty == true),
              cut.extras.isEmpty, cut.punchIn == nil, cut.zoomKeyframes?.isEmpty != false else {
            throw Failure("Remove picture-specific settings before moving this clip to a video track.")
        }
        guard cut.backdrop == nil else {
            throw Failure("Video tracks have no blurred background. Turn this clip's off before moving it.")
        }
        guard cut.orientation.isRest else {
            throw Failure("Video tracks cannot turn or flip a picture. Set this clip's rotation to 0 and its flips off before moving it.")
        }
        guard !timeline.cutaways.contains(where: {
            $0.lane == lane && start < $0.outputEnd - 1e-9 && end > $0.outputStart + 1e-9
        }) else { throw Failure("Another video occupies that track.") }
        guard cuts.count > 1 else { throw Failure("Keep at least one picture on V1.") }
        var video = Cutaway(id: UUID().uuidString, start: .t(start), end: .t(end), kind: .video,
                            asset: source.path, params: .object(["in": .number(cut.in)]))
        video.lane = lane
        video.manualRange = start...end
        video.includeAudio = cut.includeAudio ?? true
        video.adjust = cut.adjust
        video.videoGrade = cut.videoGrade
        video.stabilize = cut.stabilize
        video.hidden = cut.hidden
        video.transform = cut.transform
        video.fades = cut.fades
        // Marks count from `params.in` on an overlay, from the start of the file on V1.
        video.highlights = cut.highlights?.compactMap { $0.moved(by: -cut.in) }
        for n in cuts.indices { cuts[n].outputStart = map.entries[n].outputStart }
        cuts.remove(at: i)
        pinOverlays(&project, to: timeline)
        project.cuts = cuts
        project.cutaways.append(video)
        project.timelineEnd = max(map.duration, end)
    }

    /// Place a video over the destination picture, splitting any covered cuts.
    public static func fromVideo(_ id: String, frame: Int, source: Source, project: inout Project,
                                 timeline: RenderTimeline) throws {
        guard let own = project.cutaways.first(where: { $0.id == id }),
              let item = timeline.cutaways.first(where: { $0.id == id }), item.kind == "video" else {
            throw Failure("Video no longer available.")
        }
        guard item.crop == nil, item.motion == nil,
              item.transformKeyframes?.isEmpty != false, item.camera == nil,
              own.animateIn == nil, own.animateOut == nil else {
            throw Failure("Remove this clip's crop, keyframes, animations and camera moves before moving it to V1.")
        }
        guard own.placement.side == nil else {
            throw Failure("This clip is half of a split screen. Show it on the whole picture before moving it to V1.")
        }
        guard own.transform.map({ $0.rotation == 0 }) != false else {
            throw Failure("Set this clip's rotation to 0 before moving it to V1. There, Angle and Turn do that.")
        }
        let grid = FrameGrid(fps: project.format.fps)
        let start = max(0, grid.seconds(frame)), end = start + item.duration
        let sourceIn = item.assetIn + item.mediaOffset
        guard end > start, sourceIn >= 0, sourceIn + item.duration <= source.duration + 1e-9 else {
            throw Failure("The video does not contain this entire range.")
        }
        var cuts = TimelineBuilder.effectiveCuts(project)
        let map = TimelineMap(cuts: cuts, minimumDuration: project.timelineEnd ?? 0)
        var result: [Cut] = [], ids = Set(cuts.map(\.id))
        for (cut, entry) in zip(cuts, map.entries) {
            var left = cut
            left.outputStart = entry.outputStart
            if entry.outputEnd <= start || entry.outputStart >= end { result.append(left); continue }
            if start - entry.outputStart >= grid.seconds(1) - 1e-9 {
                if entry.outputEnd - end >= grid.seconds(1) - 1e-9 { left = left.piece(last: false) }
                left.out = entry.cutTime(atOutput: start)
                result.append(left)
            }
            if entry.outputEnd - end >= grid.seconds(1) - 1e-9 {
                var right = cut
                if start - entry.outputStart >= grid.seconds(1) - 1e-9 { right = right.piece(first: false) }
                if start > entry.outputStart { (right.id, right.transition) = (CutEditor.freshId(&ids), nil) }
                right.in = entry.cutTime(atOutput: end)
                right.outputStart = end
                result.append(right)
            }
        }
        if !project.sources.contains(where: { $0.id == source.id }) { project.sources.append(source) }
        var cut = Cut(id: CutEditor.freshId(&ids), source: source.id, in: sourceIn,
                      out: sourceIn + item.duration, outputStart: start, includeAudio: item.includeAudio ?? false)
        cut.adjust = item.adjust
        cut.videoGrade = item.videoGrade
        cut.stabilize = item.stabilize
        (cut.hidden, cut.transform, cut.fades) = (own.hidden, own.transform, own.fades)
        cut.highlights = item.highlights?.compactMap { $0.moved(by: item.assetIn) }
        result.append(cut)
        pinOverlays(&project, to: timeline)
        project.cutaways.removeAll { $0.id == id }
        cuts = result.sorted { ($0.outputStart ?? 0) < ($1.outputStart ?? 0) }
        project.cuts = cuts
        project.timelineEnd = max(map.duration, end)
    }
}
