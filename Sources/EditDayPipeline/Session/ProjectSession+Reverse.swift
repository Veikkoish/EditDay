import EditDayCore
import EditDayMedia
import Foundation

/// Reversing clips. The reversed footage is a new file next to the original, so trimming, splitting, speed and
/// export need no special case. Reversing a reversed clip goes back to the original footage.
extension ProjectSession {
    /// V1 clips and video overlays that can be reversed.
    public nonisolated static func canReverse(_ target: PrecisionTarget, in project: Project) -> Bool {
        switch target {
        case .picture(let id): TimelineBuilder.effectiveCuts(project).first { $0.id == id }?.freeze == nil
        case .graphic(let id): project.cutaways.contains { $0.id == id && $0.kind == .video && $0.asset != nil }
        case .caption, .audio: false
        }
    }

    public nonisolated static func isReversed(_ target: PrecisionTarget, in project: Project) -> Bool {
        switch target {
        case .picture(let id):
            let source = TimelineBuilder.effectiveCuts(project).first { $0.id == id }?.source
            return ReverseClip.isReversed(path: project.sources.first { $0.id == source }?.path)
        case .graphic(let id): return ReverseClip.isReversed(path: project.cutaways.first { $0.id == id }?.asset)
        case .caption, .audio: return false
        }
    }

    /// Reverses every target as one edit. Sound recorded over a V1 clip (a linked track) is reversed with it.
    /// Media is made first, without holding up other edits; `progress` receives 0…1 over all of it. Command `reverse`.
    @discardableResult
    public func reverseClips(_ targets: [PrecisionTarget], progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> ProjectSnapshot {
        let project = snapshot.project, shown = content.editing.cutaways
        var pictures: [PictureTurn] = [], overlays: [OverlayTurn] = []
        let clips = targets.filter { Self.canReverse($0, in: project) }
        let lengths = clips.map { target -> Double in
            switch target {
            case .picture(let id): TimelineBuilder.effectiveCuts(project).first { $0.id == id }.map { $0.out - $0.in } ?? 0
            case .graphic(let id): shown.first { $0.id == id }?.duration ?? 0
            case .caption, .audio: 0
            }
        }
        let total = max(lengths.reduce(0, +), 0.001)
        var finished = 0.0
        for (target, length) in zip(clips, lengths) {
            let before = finished
            let step = progress.map { report in { @Sendable (f: Double) in report((before + length * f) / total) } }
            defer { finished += length; progress?(min(1, finished / total)) }
            switch target {
            case .picture(let id): pictures.append(try await turn(picture: id, project: project, progress: step))
            case .graphic(let id):
                guard let item = shown.first(where: { $0.id == id }) else { throw .user("Its words are cut, so there is nothing to reverse.") }
                overlays.append(try await turn(overlay: item, progress: step))
            case .caption, .audio: break
            }
        }
        guard !pictures.isEmpty || !overlays.isEmpty else { throw .user("Select a video clip to reverse. A freeze frame has no direction.") }
        let count = pictures.count + overlays.count
        let turnedPictures = pictures, turnedOverlays = overlays
        return try await edit(command: "reverse", expected: nil) { project, content throws(PipelineError) in
            for turn in turnedPictures { try Self.apply(turn, to: &project, timeline: content.editing) }
            for turn in turnedOverlays {
                guard let i = project.cutaways.firstIndex(where: { $0.id == turn.before.id }), project.cutaways[i].asset == turn.before.asset,
                      let now = content.editing.cutaways.first(where: { $0.id == turn.before.id }),
                      now.mediaOffset == turn.before.mediaOffset, abs(now.duration - turn.before.duration) < 1e-6 else { throw Self.clipChanged }
                project.cutaways[i].asset = turn.asset
                let hold = project.cutaways[i].stabilize?.hold.map { max(0, turn.end - $0) }
                project.cutaways[i].stabilize?.hold = hold
                ReverseClip.mirrorTiming(&project.cutaways[i], to: turn.offset, duration: now.duration)
                var params = project.cutaways[i].params?.objectValue ?? [:]
                params["in"] = turn.assetIn > 0 ? JSONValue.number(turn.assetIn) : nil
                project.cutaways[i].params = params.isEmpty ? nil : .object(params)
            }
            return "reversed \(count) clip\(count == 1 ? "" : "s")"
        }
    }

    private static var clipChanged: PipelineError { .user("The clip changed while it was being reversed. Try again.") }

    // MARK: - V1 clips

    struct PictureTurn: Sendable {
        var before: Cut
        /// The media the clip plays after the turn. Its id is replaced by an existing source with the same path.
        var source: Source
        /// Original time at which the new media starts (its mirror point).
        var end: Double
        /// Reversed copies of recordings linked to the clip's source, paired with the track they come from.
        var sound: [(from: UUID, track: ProjectAudioTrack)]
    }

    private func turn(picture id: String, project: Project, progress: (@Sendable (Double) -> Void)?) async throws(PipelineError) -> PictureTurn {
        guard let cut = TimelineBuilder.effectiveCuts(project).first(where: { $0.id == id }),
              let source = project.sources.first(where: { $0.id == cut.source }) else { throw .user("Clip no longer available.") }
        if let from = reversal(of: source.path), let original = project.sources.first(where: { $0.path == from.original }) {
            return PictureTurn(before: cut, source: original, end: from.end, sound: [])
        }
        let window = ReverseClip.window(cut.in...cut.out, duration: source.duration)
        let made = try await reversed(source.path, window: window, progress: progress)
        var next = source
        next.path = made.path
        next.mediaId = made.mediaId
        next.role = .broll
        next.duration = window.upperBound - window.lowerBound
        next.extras = [:]
        next.blender = nil  // a reversed copy is not the render its recipe describes
        var sound: [(from: UUID, track: ProjectAudioTrack)] = []
        for track in project.audioMix?.tracks ?? [] where track.referenceSource == source.id {
            let heard = (window.lowerBound - track.offset)...(window.upperBound - track.offset)
            let usable = (track.trimIn ?? 0)...max(track.trimIn ?? 0, track.trimOut ?? .greatestFiniteMagnitude)
            guard heard.upperBound > usable.lowerBound, heard.lowerBound < usable.upperBound else { continue }
            let path = "assets/audio/reversed-\(Self.key(track.asset, heard, extra: "\(usable)")).wav"
            let file = directory.appendingPathComponent(path)
            if !FileManager.default.fileExists(atPath: file.path) {
                do {
                    try await MediaReverser.audio(directory.appendingPathComponent(track.asset), range: heard, usable: usable, to: file)
                } catch { throw .media(error) }
            }
            var copy = ProjectAudioTrack(id: UUID(), name: track.name, asset: path, referenceSource: nil, offset: 0)
            copy.sourceDuration = next.duration
            copy.level = track.level
            copy.duck = track.duck
            copy.volumeKeyframes = VolumeCurve(track.volumeKeyframes).cut(to: heard, backwards: true).stored
            copy.voice = track.voice
            copy.effect = track.effect
            copy.platforms = track.platforms
            copy.licensedPlatforms = track.licensedPlatforms
            copy.attribution = track.attribution
            sound.append((track.id, copy))
        }
        return PictureTurn(before: cut, source: next, end: window.upperBound, sound: sound)
    }

    /// The second of the source in the middle of the cover's frame, if clip `id` is where the cover is now.
    private static func coverMoment(in id: String, project: Project, map: TimelineMap, timeline: RenderTimeline) -> Double? {
        let fps = max(timeline.fps, 1)
        guard let place = project.cover?.place(in: map, duration: timeline.duration, fps: fps), !place.isMoved,
              let entry = map.entries.first(where: { $0.cutID == id }) else { return nil }
        let middle = place.time + 0.5 / fps
        return entry.outputStart <= middle && middle < entry.outputEnd ? entry.source(atOutput: middle) : nil
    }

    private static func apply(_ turn: PictureTurn, to project: inout Project, timeline: RenderTimeline) throws(PipelineError) {
        var cuts = TimelineBuilder.effectiveCuts(project)
        guard let i = cuts.firstIndex(where: { $0.id == turn.before.id }), cuts[i].source == turn.before.source,
              cuts[i].in == turn.before.in, cuts[i].out == turn.before.out else { throw clipChanged }
        // Overlays tied to words or moments of this clip keep their place on the timeline.
        let map = TimelineMap(cuts: cuts)
        if let entry = map.entries.first(where: { $0.cutID == cuts[i].id }) {
            for k in project.cutaways.indices where project.cutaways[k].manualRange == nil {
                if let item = timeline.cutaways.first(where: { $0.id == project.cutaways[k].id }),
                   item.outputStart < entry.outputEnd, item.outputEnd > entry.outputStart {
                    project.cutaways[k].manualRange = item.outputStart...item.outputEnd
                }
            }
        }
        let coverMoment = coverMoment(in: turn.before.id, project: project, map: map, timeline: timeline)
        var source = turn.source
        let known = project.sources.first { $0.path == source.path }
        if let known { source = known } else {
            var n = 1
            while project.sources.contains(where: { $0.id == "r\(n)" }) { n += 1 }
            source.id = "r\(n)"
            project.sources.append(source)
        }
        let old = cuts[i].source
        cuts[i] = ReverseClip.mirror(cuts[i], source: source.id, end: turn.end)
        project.cuts = cuts
        if let coverMoment {
            project.cover?.cut = turn.before.id
            project.cover?.source = source.id
            project.cover?.at = max(0, turn.end - coverMoment)
        }
        guard var mix = project.audioMix else { return dropUnused(old, from: &project) }
        let rows = AudioLanes.rows(mix.tracks, map: map)
        let after = TimelineMap(cuts: cuts)
        for (from, track) in turn.sound
        where !mix.tracks.contains(where: { $0.referenceSource == source.id && $0.asset == track.asset }) {
            var linked = track
            linked.referenceSource = source.id
            let row = rows.firstIndex { $0.contains(from) } ?? rows.count
            mix.tracks.append(linked)
            mix.tracks = AudioLanes.place(linked, row: row, in: mix.tracks, map: after)
        }
        project.audioMix = mix
        dropUnused(old, from: &project)
    }

    /// A reversed source nothing plays any more leaves the project with its sound; the files stay for undo.
    private static func dropUnused(_ id: String, from project: inout Project) {
        guard let source = project.sources.first(where: { $0.id == id }), ReverseClip.isReversed(path: source.path),
              !project.cuts.contains(where: { $0.source == id }) else { return }
        project.sources.removeAll { $0.id == id }
        project.audioMix?.tracks.removeAll { $0.referenceSource == id }
    }

    // MARK: - Overlays

    struct OverlayTurn: Sendable {
        var before: RenderTimeline.Cutaway
        var asset: String
        var assetIn: Double
        var offset: Double
        /// Second `s` of the old file is second `end - s` of the new one.
        var end: Double
    }

    private func turn(overlay c: RenderTimeline.Cutaway, progress: (@Sendable (Double) -> Void)?) async throws(PipelineError) -> OverlayTurn {
        if let from = reversal(of: c.asset), FileManager.default.fileExists(atPath: directory.appendingPathComponent(from.original).path) {
            let used = c.assetIn + c.mediaOffset + c.duration
            if used <= from.length + 1e-6 {
                return Self.turn(c, asset: from.original, assetIn: 0, offset: max(0, from.end - used), period: nil, end: from.end)
            }
            return Self.turn(c, asset: from.original, assetIn: from.start,
                             offset: ReverseClip.mirroredOffset(c.mediaOffset, duration: c.duration, length: from.length),
                             period: from.length, end: from.end)
        }
        let info: MediaInfo
        do { info = try await MediaProbe.probe(directory.appendingPathComponent(c.asset)) } catch { throw .media(error) }
        let first = c.assetIn + c.mediaOffset, loops = first + c.duration > info.duration + 1e-6
        let window = loops ? min(c.assetIn, info.duration)...info.duration
            : ReverseClip.window(first...(first + c.duration), duration: info.duration)
        let made = try await reversed(c.asset, window: window, progress: progress)
        let length = window.upperBound - window.lowerBound
        let offset = ReverseClip.mirroredOffset(loops ? c.mediaOffset : first - window.lowerBound, duration: c.duration, length: length)
        return Self.turn(c, asset: made.path, assetIn: 0, offset: offset, period: loops ? length : nil, end: window.upperBound)
    }

    private static func turn(_ c: RenderTimeline.Cutaway, asset: String, assetIn: Double, offset: Double,
                             period: Double?, end: Double) -> OverlayTurn {
        let at = ReverseClip.placement(c, assetIn: assetIn, offset: offset, period: period)
        return OverlayTurn(before: c, asset: asset, assetIn: at.assetIn, offset: at.offset, end: end)
    }

    // MARK: - Files

    private nonisolated static func key(_ path: String, _ range: ClosedRange<Double>, extra: String = "") -> String {
        String(ProjectSnapshot.digest(of: Data("\(path)|\(range.lowerBound)|\(range.upperBound)|\(extra)".utf8)).suffix(10))
    }

    private nonisolated static func sidecar(_ path: String) -> String { path + ".reversed.json" }

    private func reversal(of path: String) -> ReversedMedia? {
        guard ReverseClip.isReversed(path: path) else { return nil }
        return try? TranscriptFiles.read(ReversedMedia.self, directory.appendingPathComponent(Self.sidecar(path)))
    }

    /// The reversed file for `window` of a project file, made once and reused.
    private func reversed(_ path: String, window: ClosedRange<Double>,
                          progress: (@Sendable (Double) -> Void)?) async throws(PipelineError) -> (path: String, mediaId: String) {
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let relative = "\(ReverseClip.folder)/\(name)-reversed-\(Self.key(path, window)).mov"
        let file = directory.appendingPathComponent(relative)
        if !FileManager.default.fileExists(atPath: file.path) || reversal(of: relative) == nil {
            do { try await MediaReverser.video(directory.appendingPathComponent(path), range: window, to: file, progress: progress) } catch { throw .media(error) }
            try TranscriptFiles.write(ReversedMedia(original: path, start: window.lowerBound, end: window.upperBound),
                                      to: directory.appendingPathComponent(Self.sidecar(relative)))
        }
        let hash = try await io.run { () throws(PipelineError) in
            do throws(MediaError) { return try ContentHasher.sha256(file) } catch { throw .media(error) }
        }
        return (relative, hash)
    }
}
