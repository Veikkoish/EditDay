import EditDayCore
import EditDayMedia
import Foundation

public enum StabilizationChange: Sendable, Equatable {
    /// As recorded again.
    case off
    /// 0…1. Turns it on where it is off.
    case strength(Double)
    /// Hold the camera still, as it stands at this timeline second; nil = in the middle of each clip.
    case hold(Double?)
    /// Smooth the camera's movement instead of holding it.
    case smooth

    func applied(to old: Stabilization?, on clip: MarkClip) throws(PipelineError) -> Stabilization? {
        var out = old ?? Stabilization()
        switch self {
        case .off: return nil
        case .strength(let value):
            guard (0...1).contains(value) else { throw .user("Strength goes from 0 to 1.") }
            out.strength = value
        case .hold(let time): out.hold = try clip.local(time ?? (clip.start + clip.end) / 2) + clip.fileOffset
        case .smooth: out.hold = nil
        }
        return out
    }
}

/// What steadying does to one clip, for the inspector and the command line.
public struct StabilizationInfo: Sendable, Equatable {
    public let setting: Stabilization
    /// Part of the width and height that is cropped away; nil until the file is measured.
    public let cropped: Double?
    /// The recording hardly shakes as it is.
    public let wasSteady: Bool

    public static func of(_ id: String, in content: SessionContent) -> StabilizationInfo? {
        guard let clip = try? MarkClip.find(id, in: content), let setting = clip.stabilization(in: content.inputs.project) else { return nil }
        return of(setting, clip: clip, in: content)
    }

    /// Whether `id` is a video that can be steadied.
    public static func applies(to id: String, in content: SessionContent) -> Bool { (try? MarkClip.stabilizable(id, in: content)) != nil }

    /// `content` as it looks with another strength for `ids`, for the preview while a slider moves, and what that does to the
    /// first of them. Reads measurements the first time: not for the main thread.
    public static func trying(strength: Double, on ids: [String], in content: SessionContent) -> (steady: SteadySet, info: StabilizationInfo?) {
        var timeline = content.timeline, info: StabilizationInfo?
        for i in timeline.segments.indices where ids.contains("V1:" + (timeline.segments[i].cutID ?? "")) {
            timeline.segments[i].stabilize = (timeline.segments[i].stabilize ?? Stabilization()).with(strength)
        }
        for i in timeline.cutaways.indices where ids.contains(timeline.cutaways[i].id) {
            timeline.cutaways[i].stabilize = (timeline.cutaways[i].stabilize ?? Stabilization()).with(strength)
        }
        if let id = ids.first, let clip = try? MarkClip.find(id, in: content), let setting = clip.stabilization(in: content.inputs.project) {
            info = of(setting.with(strength), clip: clip, in: content)
        }
        return (StabilizationCache.existing(content.inputs, timeline: timeline), info)
    }

    static func of(_ setting: Stabilization, clip: MarkClip, in content: SessionContent) -> StabilizationInfo {
        guard let file = clip.url, let dir = content.inputs.projectDir, let motion = StabilizationCache.motion(of: file, projectDir: dir),
              let path = StabilizationCache.path(file, setting, projectDir: dir) else {
            return StabilizationInfo(setting: setting, cropped: nil, wasSteady: false)
        }
        return StabilizationInfo(setting: setting, cropped: path.cropped, wasSteady: motion.shake < CameraMotion.steady)
    }
}

private extension Stabilization {
    func with(_ strength: Double) -> Stabilization {
        var out = self
        out.strength = strength
        return out
    }
}

extension MarkClip {
    func stabilization(in project: Project) -> Stabilization? {
        switch target {
        case .video: nil
        case .cut(let id): TimelineBuilder.effectiveCuts(project).first { $0.id == id }?.stabilize
        case .overlay(let id): project.cutaways.first { $0.id == id }?.stabilize
        }
    }

    static func stabilizable(_ id: String, in content: SessionContent) throws(PipelineError) -> (clip: MarkClip, file: URL) {
        let clip = try find(id, in: content)
        guard !clip.isPhoto, let file = clip.url else { throw .user("\(id) is a photo; only videos can be stabilized.") }
        return (clip, file)
    }
}

extension ProjectSession {
    /// Changes how `ids` (`V1:<cut>` or an overlay) are steadied, as one edit. The files are measured first, so when that fails
    /// or is cancelled nothing has changed. Command `stabilize`.
    @discardableResult
    public func stabilize(_ ids: [String], _ changes: [StabilizationChange],
                          progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> ProjectSnapshot {
        guard !ids.isEmpty, Set(ids).count == ids.count else { throw .user("Name each clip once.") }
        var clips: [(id: String, file: URL, setting: Stabilization?)] = []
        for id in ids {
            let (clip, file) = try MarkClip.stabilizable(id, in: content)
            var setting = clip.stabilization(in: content.inputs.project)
            for change in changes { setting = try change.applied(to: setting, on: clip) }
            if clip.startsOver, let hold = setting?.hold, let end = await BlockingIO.run({ _ in MediaCheck.pictureEnd(file) }), end > clip.fileOffset {
                // Placed longer than its file: the frame shown there comes from a later round.
                setting?.hold = clip.fileOffset + (hold - clip.fileOffset).truncatingRemainder(dividingBy: end - clip.fileOffset)
            }
            clips.append((id, file, setting))
        }
        var files: [URL] = []
        for clip in clips where clip.setting != nil && !files.contains(clip.file) { files.append(clip.file) }
        for (n, file) in files.enumerated() {
            let count = Double(files.count)
            let motion = try await StabilizationCache.measure(file, projectDir: directory) { progress?((Double(n) + $0) / count) }
            guard motion.followed >= CameraMotion.leastFollowed else {
                throw .user("\(file.lastPathComponent) cannot be stabilized: there is too little in the picture to go by, apart from people.")
            }
        }
        let wanted = clips
        return try await edit(command: "stabilize", expected: nil) { project, content throws(PipelineError) in
            for clip in wanted {
                // Measuring takes a while: the clip may be gone or show something else.
                guard let now = try? MarkClip.stabilizable(clip.id, in: content), now.file == clip.file else {
                    throw .user("The clip changed meanwhile. Try again.")
                }
                try Self.set(clip.setting, on: clip.id, in: &project)
            }
            let what = wanted.allSatisfy { $0.setting == nil } ? "Turned off stabilization" : "Stabilized"
            return "\(what): \(wanted.count) clip\(wanted.count == 1 ? "" : "s")"
        }
    }

    private static func set(_ setting: Stabilization?, on id: String, in project: inout Project) throws(PipelineError) {
        guard id.hasPrefix("V1:") else {
            project.cutaways[try cutawayIndex(id, in: project)].stabilize = setting
            return
        }
        var cuts = TimelineBuilder.effectiveCuts(project)
        guard let i = cuts.firstIndex(where: { "V1:" + $0.id == id }) else { throw .user("No clip \(id) on V1") }
        cuts[i].stabilize = setting
        project.cuts = cuts
    }
}

extension AgentEdits {
    public func stabilize(_ ids: [String], _ changes: [StabilizationChange],
                          progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open()
        let saved = try await opened.session.stabilize(ids, changes, progress: progress)
        let content = await opened.session.content
        var lines = ids.map { id in
            guard let info = StabilizationInfo.of(id, in: content) else { return "\(id): stabilization off" }
            let how = info.setting.hold == nil ? "stabilized" : "camera held still"
            return "\(id): \(how), strength \(Format.number(info.setting.strength, 2)), crops \(Format.number((info.cropped ?? 0) * 100, 1)) %"
                + (info.wasSteady ? " (the recording was steady already, so there is little to gain)" : "")
        }
        lines[lines.count - 1] += " (v\(saved.version))"
        return AgentEditResult(version: saved.version, id: ids.count == 1 ? ids[0] : nil, lines: lines)
    }
}
