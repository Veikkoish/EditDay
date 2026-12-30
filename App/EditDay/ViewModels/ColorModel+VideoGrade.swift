import EditDayCore
import EditDayPipeline
import Foundation

/// The clips of one file: jump cuts are many clips, and are chosen together.
struct GradedFile: Identifiable, Equatable {
    let id: String
    let name: String
    let targets: [GradeTarget]

    /// In timeline order. A clip whose file is missing stands alone.
    static func all(_ clips: [GradeClip]) -> [GradedFile] {
        let groups = Dictionary(grouping: clips) { $0.url?.path ?? $0.id }
        var seen = Set<String>()
        return clips.compactMap { clip in
            let id = clip.url?.path ?? clip.id
            guard seen.insert(id).inserted, let group = groups[id] else { return nil }
            return GradedFile(id: id, name: clip.name, targets: group.map(\.target))
        }
    }
}

/// Where the grade of the whole video is drawn.
extension ColorModel {
    /// Offered on a clip once there is such a grade, or when the clip is not as it would be by itself.
    var offersVideoGrade: Bool {
        guard scope != .video, canGrade, let content = project?.content else { return false }
        if let grade = content.inputs.project.grade, !grade.isIdentity { return true }
        let wanted = Set(targets)
        return content.gradeClips.contains { wanted.contains($0.target) && $0.takesVideoGrade != ($0.media != nil) }
    }

    /// What `targets` get from the grade of the whole video. Their own values do not show it, so whatever lists those says this too.
    func fromVideo(on targets: [GradeTarget]) -> String? {
        GradeField.fromVideo(project?.content.inputs.project.grade, taking: takingVideoGrade(targets), of: targets.count)
    }

    /// The look of the whole video, while a clip that has it is graded.
    var lookFromVideo: AppliedLook? {
        guard scope != .video, takingVideoGrade(targets) > 0, let look = project?.content.inputs.project.grade?.look, look.amount >= 0.005 else { return nil }
        return look
    }

    var videoGradeReach: String {
        let all = footage.flatMap(\.targets), taking = takingVideoGrade(all)
        return taking == all.count ? "On every clip, over its own grade" : taking == 0 ? "On none of the clips" : "On \(taking) of \(all.count) clips, over their own grade"
    }

    /// How many of `targets` have it.
    func takingVideoGrade(_ targets: [GradeTarget]) -> Int {
        let saved = Set((project?.content.gradeClips ?? []).filter(\.takesVideoGrade).map(\.target))
        return targets.count { choosing[$0]?.use ?? saved.contains($0) }
    }

    /// One undo step, after what is already waiting to be saved. Asking again for what is already so does nothing.
    func useVideoGrade(_ use: Bool, on targets: [GradeTarget]) {
        guard let project, takingVideoGrade(targets) != (use ? targets.count : 0) else { return }
        saves += 1
        let id = saves
        for target in targets { choosing[target] = (use, id) }
        let earlier = saveTask, wanted = Set(targets)
        saveTask = Task { [weak self, weak project] in
            await earlier?.value
            _ = await project?.commit { session throws(PipelineError) in try await session.useVideoGrade(use, on: wanted) }
            guard let self else { return }
            self.choosing = self.choosing.filter { $0.value.save != id }
            self.retarget()
            self.preview()
        }
    }

    /// Moves a look to the whole video and shows it there, where its amount and its clips are.
    func applyToTimeline(_ look: AppliedLook) {
        let changed = save(.lookOnTimeline(look, clips: clips), note: "\(look.name) on the timeline")
        if changed { preview() }
        scope = .video
        notice = changed ? "\(look.name) is on the timeline" : "\(look.name) is already on the timeline"
    }
}
