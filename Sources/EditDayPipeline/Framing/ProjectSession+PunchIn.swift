import EditDayCore
import EditDayMedia
import Foundation

public enum PunchInChange: Sendable, Equatable {
    /// Every other jump cut of a recording goes closer, the clips between show as recorded. Nil = 1.12.
    case alternate(Double?)
    /// These clips go this much closer. Nil = what they have, or 1.12.
    case set(Double?)
    case off

    var scale: Double? {
        switch self {
        case .alternate(let scale), .set(let scale): scale
        case .off: nil
        }
    }
}

public struct PunchInResult: Sendable, Equatable {
    public var snapshot: ProjectSnapshot
    /// Clips that are closer now, and how much.
    public var closer: [String: Double] = [:]
    /// Less close than asked for, or the picture would get soft.
    public var reduced: [String] = []
    /// They have too few pixels to go closer at all.
    public var soft: [String] = []
    /// They have a zoom of their own, which stays.
    public var zoomed: [String] = []
    /// No face was seen, so they go closer about the middle.
    public var faceless: [String] = []

    /// What did not go as asked, in words; empty when all did.
    public func remarks(_ named: ([String]) -> String) -> [String] {
        [(reduced, "less, to stay sharp"), (soft, "left as recorded, too few pixels to go closer"), (zoomed, "left alone, own zoom"),
         (faceless, "about the middle, no face seen")].compactMap { ids, why in ids.isEmpty ? nil : "\(named(ids)): \(why)" }
    }
}

extension ProjectSession {
    /// Shows V1 clips a little closer, about the speaker's face, or as recorded again; nil = all clips. One edit. Faces are measured
    /// first, so when that fails or is cancelled nothing has changed. Command `punch-in`.
    @discardableResult
    public func punchIn(_ ids: [String]?, _ change: PunchInChange, progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> PunchInResult {
        if let scale = change.scale, !PunchIn.range.contains(scale) {
            throw .user("A punch-in is \(Format.number(PunchIn.range.lowerBound)) to \(Format.number(PunchIn.range.upperBound)) times as close.")
        }
        for id in ids ?? [] where !content.timeline.segments.contains(where: { $0.cutID == id }) { throw .user("No clip \(id) on V1.") }
        var result = PunchInResult(snapshot: snapshot)
        let clips = content.timeline.segments.filter { ids?.contains($0.cutID ?? "") ?? true }
        let next: [String: PunchIn?]
        (next, result) = try await Self.punchIns(ids, change, on: content, result, progress: progress)
        let wanted = next, sources = Dictionary(clips.map { ($0.cutID ?? "", $0.sourceId) }, uniquingKeysWith: { a, _ in a })
        let count = result.closer.count
        // Nothing to change because the recording allows no more: say that, not that all is as asked.
        let most = result.reduced.isEmpty ? nil : result.reduced.compactMap { result.closer[$0] }.max()
        result.snapshot = try await edit(command: "punch-in", expected: nil) { project, _ throws(PipelineError) in
            var cuts = TimelineBuilder.effectiveCuts(project), changed = 0
            for (id, punch) in wanted {
                guard let i = cuts.firstIndex(where: { $0.id == id }), cuts[i].source == sources[id] else { throw .user("The clip changed meanwhile. Try again.") }
                guard cuts[i].punchIn != punch else { continue }
                cuts[i].punchIn = punch
                changed += 1
            }
            if changed == 0, let most { throw .user("The recording cannot be shown closer than \(Format.number(most))× and stay sharp.") }
            guard changed > 0 else { throw .user(count == 0 ? "There are no punch-ins." : "The clips are like that already.") }
            project.cuts = cuts
            return count == 0 ? "Removed \(counted(changed, "punch-in"))" : "Punch-in on \(counted(count, "clip"))"
        }
        return result
    }

    /// Works out punch-ins on a timeline that need not be the saved one, after looking for faces.
    static func punchIns(_ ids: [String]?, _ change: PunchInChange, on content: SessionContent, _ start: PunchInResult,
                         progress: (@Sendable (Double) -> Void)?) async throws(PipelineError) -> ([String: PunchIn?], PunchInResult) {
        let clips = content.timeline.segments.filter { ids?.contains($0.cutID ?? "") ?? true }
        if change == .off { return (Dictionary(clips.map { ($0.cutID ?? "", nil) }, uniquingKeysWith: { a, _ in a }), start) }
        let limits = try await closest(change, on: content, clips: clips, ids: ids, progress: progress)
        return try planned(change, on: content, clips: clips, ids: ids, limits: limits, start)
    }

    /// How close each recording may be shown, after looking for faces in those that need it.
    private static func closest(_ change: PunchInChange, on content: SessionContent, clips: [RenderTimeline.Segment], ids: [String]?,
                         progress: (@Sendable (Double) -> Void)?) async throws(PipelineError) -> [String: Double] {
        let inputs = content.inputs
        guard let dir = inputs.projectDir else { throw .user("no project folder") }
        var needed = clips.compactMap(\.cutID)
        if case .alternate = change {
            // Nothing is measured for a timeline without jump cuts.
            needed = content.timeline.alternatingPunchIns(ids.map(Set.init)).closer
        }
        var files: [URL] = []
        for clip in clips where needed.contains(clip.cutID ?? "") {
            if let file = FaceCache.file(clip.sourceId, inputs), !files.contains(file) { files.append(file) }
        }
        for (n, file) in files.enumerated() {
            let count = Double(files.count)
            _ = try await FaceCache.measure(file, projectDir: dir) { progress?((Double(n) + $0) / count) }
        }
        var out: [String: Double] = [:]
        for clip in clips {
            guard let id = clip.cutID, let file = FaceCache.file(clip.sourceId, inputs), let track = FaceCache.track(of: file, projectDir: dir) else { continue }
            let steadied = clip.stabilize.flatMap { StabilizationCache.path(file, $0, projectDir: dir)?.zoom } ?? 1
            out[id] = PunchIn.closest(picture: (track.width, track.height),
                                      video: (Double(inputs.timeline.width), Double(inputs.timeline.height)), steadied: steadied,
                                      orientation: clip.orientation ?? ClipOrientation(), fits: clip.fits)
        }
        return out
    }

    private static func planned(_ change: PunchInChange, on content: SessionContent, clips: [RenderTimeline.Segment], ids: [String]?, limits: [String: Double],
                         _ start: PunchInResult) throws(PipelineError) -> ([String: PunchIn?], PunchInResult) {
        var result = start, next: [String: PunchIn?] = [:]
        let inputs = content.inputs, soft = Set(limits.filter { $0.value < PunchIn.range.lowerBound }.keys)
        let own = Set(clips.filter { $0.zoomKeyframes?.isEmpty == false }.compactMap(\.cutID))
        let closer: [String]
        if case .alternate = change {
            let plan = content.timeline.alternatingPunchIns(ids.map(Set.init), cannot: soft)
            closer = plan.closer
            result.zoomed = plan.zoomed
            // Clips with an own zoom are left alone altogether.
            for id in plan.wide where !own.contains(id) { next[id] = .some(nil) }
            result.soft = content.timeline.alternatingPunchIns(ids.map(Set.init)).closer.filter(soft.contains)
        } else {
            let asked = clips.compactMap(\.cutID)
            result.zoomed = asked.filter(own.contains)
            result.soft = asked.filter { soft.contains($0) && !own.contains($0) }
            closer = asked.filter { !own.contains($0) && !soft.contains($0) }
        }
        guard !closer.isEmpty else {
            if !result.soft.isEmpty { throw .user("The recording has too few pixels to be shown closer and stay sharp.") }
            throw .user(result.zoomed.isEmpty ? "There is no jump cut here: two clips that touch, from one recording with a part removed between them."
                : "These clips have a zoom of their own. Remove its keyframes first.")
        }
        for clip in clips where closer.contains(clip.cutID ?? "") {
            guard let id = clip.cutID, let dir = inputs.projectDir, let file = FaceCache.file(clip.sourceId, inputs) else { continue }
            let old = clip.punchIn, asked = change.scale ?? (change == .set(nil) ? old?.scale : nil) ?? PunchIn.defaultScale
            // Rounded down: 1.125 stays within the limit as 1.12.
            let scale = min(asked, ((limits[id] ?? asked) * 100 + 1e-6).rounded(.down) / 100)
            if scale < asked { result.reduced.append(id) }
            let steady = clip.stabilize.flatMap { StabilizationCache.path(file, $0, projectDir: dir) }
            let face = FaceCache.track(of: file, projectDir: dir)?.place(in: clip.freeze.map { ($0 - 0.5)...($0 + 0.5) } ?? clip.sourceIn...clip.sourceOut, steady: steady)
            if face == nil { result.faceless.append(id) }
            next[id] = PunchIn(scale: scale, x: face?.x, y: face?.y, extras: old?.extras ?? [:])
            result.closer[id] = scale
        }
        return (next, result)
    }
}
