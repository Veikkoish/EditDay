import EditDayCore
import Foundation

/// Which clips the grade of the whole video is drawn on, and moving a look from clips to all of them.
extension GradeEdit {
    /// Only a choice that differs from what the clip does by itself is written down.
    static func useVideoGrade(_ use: Bool, on targets: some Sequence<GradeTarget>, in project: inout Project) throws(PipelineError) {
        var cuts = TimelineBuilder.effectiveCuts(project), touchedCuts = false
        for target in targets {
            switch target {
            case .video: throw .user("Name clips, not the video.")
            case .cut(let id):
                guard let i = cuts.firstIndex(where: { $0.id == id }) else { throw .user("No clip \(target.id). See eday grade.") }
                cuts[i].videoGrade = use ? nil : false
                touchedCuts = true
            case .overlay(let id):
                guard let i = project.cutaways.firstIndex(where: { $0.id == id }) else { throw .user("No clip \(id). See eday grade.") }
                let kind = project.cutaways[i].kind
                guard kind == .photo || kind == .video else { throw .user("\(id) is a motion graphic; it keeps its own colors.") }
                project.cutaways[i].videoGrade = use == (kind == .video) ? nil : use
            }
        }
        if touchedCuts { project.cuts = cuts }
    }
}

extension GradeChange {
    /// Puts a look on the whole video. The clips the video's grade is drawn on lose their own look, or theirs would be
    /// drawn under it; their corrections stay, and so does everything on the clips that are left out.
    public static func lookOnTimeline(_ look: AppliedLook, clips: [GradeClip]) -> GradeChange {
        GradeChange([.video] + clips.filter(\.takesVideoGrade).map(\.target)) { target, grade in
            grade.look = target == .video ? look : nil
        }
    }
}

extension ProjectSession {
    /// Draws the grade of the whole video on these clips, or not, as one undo step. Clips that are gone are skipped.
    @discardableResult
    public func useVideoGrade(_ use: Bool, on targets: Set<GradeTarget>, expected: EditBase? = nil) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "grade", expected: expected) { project, content throws(PipelineError) in
            let there = content.gradeClips.map(\.target).filter(targets.contains)
            guard !there.isEmpty else { throw .user("These clips are no longer in the edit.") }
            try GradeEdit.useVideoGrade(use, on: there, in: &project)
            return "Video grade \(use ? "on" : "off"): \(there.count == 1 ? there[0].id : "\(there.count) clips")"
        }
    }
}

extension AgentEdits {
    /// `eday grade include` and `exclude`.
    public func useVideoGrade(_ use: Bool, _ names: [String], sameFootage: Bool = false) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open()
        let targets = try Self.targets(names, sameFootage: sameFootage, in: opened.content)
        guard !targets.contains(.video) else { throw .user("Name clips, not the video.") }
        let wanted = Set(targets), changed = opened.content.gradeClips.filter { wanted.contains($0.target) && $0.takesVideoGrade != use }.map(\.target)
        guard !changed.isEmpty else { return AgentEditResult(version: opened.base.version, id: nil, lines: ["already so; nothing changed"]) }
        let saved = try await opened.session.useVideoGrade(use, on: Set(changed), expected: opened.base)
        let ids = changed.prefix(GradeReport.maxIDs).map(\.id).joined(separator: " "), more = changed.count - GradeReport.maxIDs
        return AgentEditResult(version: saved.version, id: changed.count == 1 ? changed[0].id : nil,
                               lines: ["\(use ? "with" : "without") the video grade: \(ids)\(more > 0 ? " +\(more)" : "") (v\(saved.version))"])
    }
}
