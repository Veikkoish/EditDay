import EditDayCore
import Foundation

/// The colours of a project in a few lines: how clips measure, what is odd about them, what is set. `eday grade`.
public struct GradeReport: Codable, Sendable, Equatable {
    /// Clips of one file with the same grade and much the same light.
    public struct Group: Codable, Sendable, Equatable {
        public var ids: [String]
        public var name: String
        /// Timeline seconds of the first clip.
        public var start: Double
        public var source: FrameMeasure
        /// With all grades drawn; nil when there are none.
        public var graded: FrameMeasure?
        public var grade: String
        public var notes: [String]
    }

    public var title: String
    public var version: Int
    public var video: String
    public var groups: [Group]
    /// Clips whose file could not be read.
    public var unread: [String]
    /// LUTs that do not show, and why.
    public var luts: [String]?

    static let maxIDs = 6

    public var humanLines: [String] {
        var lines = ["\(title) v\(version). black/mid/white and saturation in %, ungraded → graded",
                     "video: \(video.isEmpty ? "no grade" : video)"]
        for g in groups {
            let more = g.ids.count - Self.maxIDs
            let ids = g.ids.prefix(Self.maxIDs).joined(separator: " ") + (more > 0 ? " +\(more)" : "")
            let change = g.graded.map { " → " + Self.levels($0) } ?? ""
            let notes = g.notes.isEmpty ? "" : "  [\(g.notes.joined(separator: ", "))]"
            lines.append("\(ids)  \(TimelineItem.short(g.name)) @\(Format.number(g.start, 1))s  \(Self.levels(g.source))\(change)\(notes)")
            if !g.grade.isEmpty { lines.append("  " + g.grade) }
        }
        if !unread.isEmpty { lines.append("could not read: " + unread.joined(separator: " ")) }
        return lines + (luts ?? [])
    }

    private static func levels(_ m: FrameMeasure) -> String {
        [m.black, m.mid, m.white].map { String(Int(($0 * 100).rounded())) }.joined(separator: "/") + " s\(Int((m.saturation * 100).rounded()))"
    }

    static func make(content: SessionContent, version: Int) async -> GradeReport {
        let clips = content.gradeClips, items = await GradeMeasuring.measure(clips), video = content.inputs.project.grade
        var groups: [[GradeMeasuring.Measured]] = []
        for item in items {
            let at = groups.firstIndex { group in
                group[0].clip.url == item.clip.url && group[0].clip.grade == item.clip.grade
                    && group[0].clip.takesVideoGrade == item.clip.takesVideoGrade
                    && abs(group[0].measure.mid - item.measure.mid) < 0.08 && abs(group[0].measure.warmth - item.measure.warmth) < 0.25
            }
            if let at { groups[at].append(item) } else { groups.append([item]) }
        }
        let read = Set(items.map(\.clip.id))
        let missing = content.inputs.projectDir.map { LUTFiles.problems(content.inputs.project, projectDir: $0) } ?? []
        return GradeReport(
            title: content.inputs.project.title, version: version, video: video.map(GradeField.summary) ?? "",
            groups: groups.compactMap { group in
                guard let source = FrameMeasure.average(group.map(\.measure)) else { return nil }
                let first = group[0], takes = first.clip.takesVideoGrade
                let grades = [first.clip.grade, takes ? video : nil]
                let graded = grades.allSatisfy { $0?.isIdentity ?? true } ? nil
                    : FrameMeasure.average(group.prefix(4).compactMap { GradeMeasuring.graded($0, grades, luts: content.timeline.luts) })
                return Group(ids: group.map(\.clip.id), name: first.clip.name, start: first.clip.start, source: source, graded: graded,
                             grade: GradeField.summary(first.clip.grade), notes: (graded ?? source).warnings + (takes || first.clip.media == nil ? [] : ["without the video grade"])
                                 + (takes && first.clip.media == nil ? ["with the video grade"] : []))
            },
            unread: clips.map(\.id).filter { !read.contains($0) }, luts: missing.isEmpty ? nil : missing)
    }
}
