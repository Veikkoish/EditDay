import EditDayCore
import EditDayMedia
import Foundation

/// What a grade belongs to. Written `video`, `V1:<cut>` or a cutaway id, as `eday here` prints them.
public enum GradeTarget: Hashable, Sendable {
    /// The whole video, over every clip's own grade.
    case video
    case cut(String)
    case overlay(String)

    public var id: String {
        switch self {
        case .video: "video"
        case .cut(let id): "V1:" + id
        case .overlay(let id): id
        }
    }
}

/// A clip that can be graded: a V1 clip, or a photo or video over it.
public struct GradeClip: Sendable, Equatable, Identifiable {
    public let target: GradeTarget
    public let name: String
    /// Timeline seconds.
    public let start: Double, end: Double
    /// Higher is drawn later: V1 is the lowest.
    public let lane: Int
    public let grade: ColorAdjust
    /// Whether the grade of the whole video is drawn on it too.
    public let takesVideoGrade: Bool
    /// Its file, and where in it the clip begins and ends (nil for a photo).
    public let url: URL?
    public let media: ClosedRange<Double>?
    public var id: String { target.id }

    /// Moments that stand for the clip.
    func shots(_ fractions: [Double]) -> [FrameStats.Shot] {
        guard let url else { return [] }
        guard let media else { return [FrameStats.Shot(url: url, time: nil)] }
        return fractions.map { FrameStats.Shot(url: url, time: media.lowerBound + (media.upperBound - media.lowerBound) * $0) }
    }
}

extension SessionContent {
    /// Every clip that can be graded, in timeline order, the lower one first where they start together.
    public var gradeClips: [GradeClip] {
        let cuts = timeline.segments.enumerated().map { i, s in
            let file = inputs.sources[s.sourceId]
            let name = inputs.project.sources.first { $0.id == s.sourceId }.map { URL(fileURLWithPath: $0.path).lastPathComponent }
            return GradeClip(target: .cut(s.cutID ?? "c\(i + 1)"), name: name ?? s.sourceId, start: s.outputStart, end: s.outputEnd, lane: .min,
                             grade: s.adjust ?? ColorAdjust(), takesVideoGrade: s.takesVideoGrade, url: file, media: s.shownRange)
        }
        let names = Dictionary(inputs.project.cutaways.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let overlays = timeline.cutaways.filter { $0.kind == "photo" || $0.kind == "video" }.map { c in
            // Extra video tracks (negative lanes) lie under the graphics, the later ones on top.
            let from = c.assetIn + c.mediaOffset
            return GradeClip(target: .overlay(c.id), name: names[c.id] ?? c.id, start: c.outputStart, end: c.outputEnd,
                             lane: c.lane < 0 ? -100 - c.lane : c.lane, grade: c.adjust ?? ColorAdjust(), takesVideoGrade: c.takesVideoGrade,
                             url: inputs.cutawayAssets[c.id], media: c.kind == "photo" ? nil : from...(from + c.duration))
        }
        return (cuts + overlays).sorted { ($0.start, $0.lane) < ($1.start, $1.lane) }
    }

    /// The clip whose picture is on top at `time`.
    public func gradeClip(at time: Double) -> GradeClip? {
        gradeClips.filter { $0.start <= time && time < $0.end }.max { $0.lane < $1.lane }
    }

    public func grade(of target: GradeTarget) -> ColorAdjust? {
        if target == .video { return inputs.project.grade ?? ColorAdjust() }
        return gradeClips.first { $0.target == target }?.grade
    }

    /// `target` and every other clip of the same file.
    public func sameFootage(as target: GradeTarget) -> [GradeTarget] { gradeClips.sameFootage(as: target) }

    /// Whether `other` shows the same edit with different colours, so a preview can be regraded in place.
    public func differsOnlyInGrades(from other: SessionContent) -> Bool {
        func plain(_ content: SessionContent) -> SessionContent {
            var out = content
            out.inputs.project = GradeEdit.stripped(content.inputs.project)
            out.inputs.detailed.timeline = content.timeline.ungraded
            return out
        }
        return self != other && plain(self) == plain(other)
    }
}

extension [GradeClip] {
    /// `target` and every other clip of the same file. A clip whose file is missing stands alone.
    public func sameFootage(as target: GradeTarget) -> [GradeTarget] {
        guard let url = first(where: { $0.target == target })?.url else { return [target] }
        return filter { $0.url == url }.map(\.target)
    }
}

/// One edit of some grades. `edit` sets only the control that was moved, to a fixed value: clips graded together keep
/// the rest of their grade, an edit an agent made meanwhile survives, and drawing it twice changes nothing.
public struct GradeChange: Sendable {
    public typealias Edit = @Sendable (GradeTarget, inout ColorAdjust) -> Void
    public let targets: Set<GradeTarget>
    public let edit: Edit

    public init(_ targets: some Sequence<GradeTarget>, _ edit: @escaping Edit) { self.targets = Set(targets); self.edit = edit }

    public func applied(to grade: ColorAdjust, of target: GradeTarget) -> ColorAdjust {
        guard targets.contains(target) else { return grade }
        var out = grade
        edit(target, &out)
        return out
    }

    /// The new grades of the targets `content` still has, where they differ from what they are.
    public func grades(in content: SessionContent) -> [GradeTarget: ColorAdjust] {
        var out: [GradeTarget: ColorAdjust] = [:]
        let clips = Dictionary(content.gradeClips.map { ($0.target, $0.grade) }, uniquingKeysWith: { a, _ in a })
        for target in targets {
            guard let old = target == .video ? content.grade(of: .video) : clips[target] else { continue }
            let new = applied(to: old, of: target).clamped
            if new != old.clamped { out[target] = new }
        }
        return out
    }

    /// Draws the change on a timeline, before it is saved.
    public func apply(to timeline: inout RenderTimeline) {
        if targets.contains(.video) { timeline.grade = applied(to: timeline.grade ?? ColorAdjust(), of: .video) }
        for i in timeline.segments.indices {
            guard let id = timeline.segments[i].cutID, targets.contains(.cut(id)) else { continue }
            timeline.segments[i].adjust = applied(to: timeline.segments[i].adjust ?? ColorAdjust(), of: .cut(id))
        }
        for i in timeline.cutaways.indices {
            let target = GradeTarget.overlay(timeline.cutaways[i].id)
            guard targets.contains(target), timeline.cutaways[i].kind != "motion" else { continue }
            timeline.cutaways[i].adjust = applied(to: timeline.cutaways[i].adjust ?? ColorAdjust(), of: target)
        }
    }
}

extension RenderTimeline {
    /// The same edit without any grade.
    public var ungraded: RenderTimeline {
        var out = self
        out.grade = nil
        out.luts = [:]
        for i in out.segments.indices { out.segments[i].adjust = nil; out.segments[i].videoGrade = nil }
        for i in out.cutaways.indices { out.cutaways[i].adjust = nil; out.cutaways[i].videoGrade = nil }
        return out
    }
}

/// Pure changes to the grades of a project.
public enum GradeEdit {
    public static func set(_ grades: [GradeTarget: ColorAdjust], in project: inout Project) throws(PipelineError) {
        var cuts = TimelineBuilder.effectiveCuts(project), touchedCuts = false
        for (target, raw) in grades {
            let clamped = raw.clamped
            // A look or LUT at 0% draws nothing but stays, so its amount can be turned up again.
            let value = clamped.isIdentity && clamped.look == nil && clamped.lut == nil ? nil : clamped
            switch target {
            case .video: project.grade = value
            case .cut(let id):
                guard let i = cuts.firstIndex(where: { $0.id == id }) else { throw .user("No clip \(target.id). See eday grade.") }
                cuts[i].adjust = value
                touchedCuts = true
            case .overlay(let id):
                guard let i = project.cutaways.firstIndex(where: { $0.id == id }) else { throw .user("No clip \(id). See eday grade.") }
                guard project.cutaways[i].kind == .photo || project.cutaways[i].kind == .video else {
                    throw .user("\(id) is a motion graphic; it keeps its own colors.")
                }
                project.cutaways[i].adjust = value
            }
        }
        if touchedCuts { project.cuts = cuts }
    }

    static func summary(_ grades: [GradeTarget: ColorAdjust], note: String?) -> String {
        let what = grades.count == 1 ? (grades.first?.key.id ?? "") : "\(grades.count) clips"
        return "\(note ?? "Graded"): \(what)"
    }

    static func stripped(_ project: Project) -> Project {
        var out = project
        out.version = 0
        out.grade = nil
        out.cuts = TimelineBuilder.effectiveCuts(project)
        for i in out.cuts.indices { out.cuts[i].adjust = nil; out.cuts[i].videoGrade = nil }
        for i in out.cutaways.indices { out.cutaways[i].adjust = nil; out.cutaways[i].videoGrade = nil }
        return out
    }
}

extension ProjectSession {
    /// Saves grades as one undo step.
    @discardableResult
    public func setGrades(_ grades: [GradeTarget: ColorAdjust], note: String? = nil, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard !grades.isEmpty else { throw .user("No clip to grade.") }
        return try await edit(command: "grade", expected: expected) { project, _ throws(PipelineError) in
            try GradeEdit.set(grades, in: &project)
            return GradeEdit.summary(grades, note: note)
        }
    }

    /// Saves a change made in the app as one undo step. If someone else saved meanwhile, it is made again on theirs.
    @discardableResult
    public func regrade(_ change: GradeChange, note: String? = nil) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "grade") { project, content throws(PipelineError) in
            let grades = change.grades(in: content)
            guard change.targets.contains(where: { content.grade(of: $0) != nil }) else { throw .user("These clips are no longer in the edit.") }
            try GradeEdit.set(grades, in: &project)
            return GradeEdit.summary(grades, note: note)
        }
    }
}
