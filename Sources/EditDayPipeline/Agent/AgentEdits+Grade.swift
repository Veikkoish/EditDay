import CoreGraphics
import EditDayCore
import EditDayMedia
import Foundation

/// Grading for `eday grade`. Targets are `video` (the whole video, one grade over every clip), `clips` (each clip's own)
/// or clip ids.
extension AgentEdits {
    public func gradeReport() async throws(PipelineError) -> GradeReport {
        let opened = try await open()
        return await GradeReport.make(content: opened.content, version: opened.base.version)
    }

    static func targets(_ names: [String], sameFootage: Bool = false, in content: SessionContent) throws(PipelineError) -> [GradeTarget] {
        let clips = content.gradeClips
        var out: [GradeTarget] = []
        for name in names {
            switch name {
            case "video": out.append(.video)
            case "clips": out += clips.map(\.target)
            default:
                guard let clip = clips.first(where: { $0.id == name }) else {
                    let motion = content.inputs.project.cutaways.contains { $0.id == name }
                    throw .user(motion ? "\(name) is not a photo or video on the timeline, so it cannot be graded."
                                       : "No clip \(name). Use video, clips or an id from eday grade.")
                }
                out += sameFootage ? content.sameFootage(as: clip.target) : [clip.target]
            }
        }
        var seen = Set<GradeTarget>()
        return out.filter { seen.insert($0).inserted }
    }

    /// The one clip (or the video) that `name` stands for.
    private static func single(_ name: String, in content: SessionContent) throws(PipelineError) -> GradeTarget {
        guard name != "clips", let target = try targets([name], in: content).first else { throw .user("Name one clip, not \(name).") }
        return target
    }

    /// Measures clips; those that cannot be read are an error only when there is nothing else.
    private static func measure(_ targets: [GradeTarget], in content: SessionContent) async throws(PipelineError)
        -> (items: [GradeMeasuring.Measured], unread: [String]) {
        guard !targets.isEmpty else { throw .user("No clip to grade.") }
        let wanted = Set(targets), clips = content.gradeClips.filter { wanted.contains($0.target) }
        let items = await GradeMeasuring.measure(clips), read = Set(items.map(\.clip.id))
        let unread = clips.map(\.id).filter { !read.contains($0) }
        guard !items.isEmpty else { throw .user("Could not read \(unread.prefix(GradeReport.maxIDs).joined(separator: " ")).") }
        return (items, unread)
    }

    /// Runs `change` on the current grade of each target and saves the result as one version.
    func regrade(_ opened: Opened, _ targets: [GradeTarget], note: String, unread: [String] = [],
                         _ change: (GradeTarget, ColorAdjust) throws(PipelineError) -> ColorAdjust) async throws(PipelineError) -> AgentEditResult {
        guard !targets.isEmpty else { throw .user("No clip to grade.") }
        var grades: [GradeTarget: ColorAdjust] = [:]
        for target in targets {
            let old = opened.content.grade(of: target) ?? ColorAdjust(), new = try change(target, old).clamped
            if new != old { grades[target] = new }
        }
        let missed = unread.isEmpty ? [] : ["could not read: " + unread.joined(separator: " ")]
        guard !grades.isEmpty else { return AgentEditResult(version: opened.base.version, id: nil, lines: ["already so; nothing changed"] + missed) }
        let saved = try await opened.session.setGrades(grades, note: note, expected: opened.base)
        var lines = ["\(note): \(grades.count == 1 ? (grades.first?.key.id ?? "") : "\(grades.count) clips") (v\(saved.version))"]
        // Equal results on one line, so a long edit stays short.
        for (summary, same) in Dictionary(grouping: grades, by: { GradeField.summary($0.value) }).sorted(by: { $0.value.count > $1.value.count }).prefix(12) {
            let ids = same.map(\.key.id).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let more = ids.count - GradeReport.maxIDs
            lines.append("  \(ids.prefix(GradeReport.maxIDs).joined(separator: " "))\(more > 0 ? " +\(more)" : "")  \(summary.isEmpty ? "no grade" : summary)")
        }
        return AgentEditResult(version: saved.version, id: grades.count == 1 ? grades.first?.key.id : nil, lines: lines + missed)
    }

    public func setGrade(_ names: [String], fields: [String], sameFootage: Bool = false) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open()
        return try await regrade(opened, Self.targets(names, sameFootage: sameFootage, in: opened.content), note: "Graded") { _, old throws(PipelineError) in
            var grade = old
            for field in fields {
                do throws(GradeField.Problem) { try GradeField.apply(field, to: &grade) } catch { throw .user(error.message) }
            }
            return grade
        }
    }

    /// Corrects exposure, tone and white balance of clips from what they measure.
    public func autoGrade(_ names: [String]) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open()
        var targets = try Self.targets(names, in: opened.content)
        // Drawings and screenshots are not badly exposed; a photo is corrected only when named.
        if names == ["clips"] {
            let photos = Set(opened.content.gradeClips.filter { $0.media == nil }.map(\.target))
            targets.removeAll { photos.contains($0) }
        }
        guard !targets.contains(.video) else { throw .user("auto corrects clips one by one; use clips or ids.") }
        let (items, unread) = try await Self.measure(targets, in: opened.content), found = GradeMeasuring.corrections(items)
        return try await regrade(opened, targets, note: "Auto corrected", unread: unread) { target, old in found[target] ?? old }
    }

    /// Corrects clips until they measure like `reference` does with its own grade.
    public func matchGrade(_ reference: String, _ names: [String]) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open(), content = opened.content
        let source = try Self.single(reference, in: content)
        let targets = try Self.targets(names, in: content).filter { $0 != source }
        guard source != .video, !targets.contains(.video) else { throw .user("match works on clips; use clips or ids.") }
        guard !targets.isEmpty else { throw .user("No clip to grade.") }
        let (items, unread) = try await Self.measure(targets + [source], in: content)
        guard let model = items.first(where: { $0.clip.target == source }), let goal = GradeMeasuring.graded(model, [model.clip.grade], luts: content.timeline.luts) else {
            throw .user("Cannot read \(reference).")
        }
        let found = GradeMeasuring.corrections(items.filter { $0.clip.target != source }, goal: .match(goal))
        return try await regrade(opened, targets, note: "Matched to \(reference)", unread: unread) { target, old in found[target] ?? old }
    }

    /// Puts a look on targets, or takes it off with `none`. The rest of their grade stays.
    public func applyLook(_ name: String, _ names: [String], amount: Double?, library: LookLibrary = LookLibrary()) async throws(PipelineError) -> AgentEditResult {
        let look = name.lowercased() == "none" ? nil : try library.look(named: name)
        let opened = try await open(), targets = try Self.targets(names, in: opened.content)
        let applied = try look.map { look throws(PipelineError) in try library.applied(look, amount: amount ?? 1, to: projectDir) }
        return try await regrade(opened, targets, note: look.map { "Look \($0.name)" } ?? "Look removed") { _, old in
            var grade = old
            grade.look = applied
            return grade
        }
    }

    public func copyGrade(_ from: String, _ names: [String]) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open()
        let source = try Self.single(from, in: opened.content)
        guard let grade = opened.content.grade(of: source) else { throw .user("No grade to copy.") }
        return try await regrade(opened, Self.targets(names, in: opened.content).filter { $0 != source }, note: "Grade copied from \(from)") { _, _ in grade }
    }

    public func resetGrade(_ names: [String]) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open()
        return try await regrade(opened, Self.targets(names, in: opened.content), note: "Grade reset") { _, _ in ColorAdjust() }
    }

    public func saveLook(_ name: String, from: String, note: String, replacing: Bool = false, library: LookLibrary = LookLibrary()) async throws(PipelineError) -> ColorLook {
        let opened = try await open()
        guard let grade = opened.content.grade(of: try Self.single(from, in: opened.content)) else { throw .user("No grade to save.") }
        if !replacing, let old = library.saved(named: name) { throw .user("You already have a look named \"\(old.name)\". Use --replace, or another name.") }
        return try library.save(name: name, note: note, grade: grade, from: projectDir, replacing: replacing)
    }

    /// A picture to judge grades by, `derived/agent-grade.png`: each clip before and after, or one clip under every look.
    public func gradeSheet(_ names: [String], looks: Bool, library: LookLibrary = LookLibrary()) async throws(PipelineError) -> (url: URL, lines: [String]) {
        let opened = try await open(), content = opened.content, video = content.inputs.project.grade, luts = content.timeline.luts
        let wanted = Set(try Self.targets(names, in: content))
        var clips = content.gradeClips.filter { wanted.contains($0.target) }
        guard !clips.isEmpty else { throw .user("No clip to show.") }
        var tiles: [GradeSheet.Tile] = [], lines: [String]
        if looks {
            guard let item = await GradeMeasuring.measure([clips[0]], at: [0.5]).first, let frame = item.frames.first else { throw .user("Cannot read \(clips[0].id).") }
            var own = item.clip.grade
            own.look = nil
            tiles.append(.init(label: "no look", images: [GradeRenderer.image(frame, grades: [own], luts: luts)].compactMap { $0 }))
            let all = library.all, tables = luts.merging(library.luts(of: all)) { mine, _ in mine }
            tiles += all.map { look in
                .init(label: look.name, images: [GradeRenderer.image(frame, grades: [own, look.grade], luts: tables)].compactMap { $0 })
            }
            lines = ["\(item.clip.id) under each look"]
        } else {
            // One clip per file and grade is enough to judge a long edit.
            var seen: [GradeClip] = []
            if names == ["clips"] {
                clips = clips.filter { clip in
                    if seen.contains(where: { $0.url == clip.url && $0.grade == clip.grade && $0.takesVideoGrade == clip.takesVideoGrade }) { return false }
                    seen.append(clip)
                    return true
                }
            }
            let all = clips.count
            clips = Array(clips.prefix(GradeSheet.maxPairs))
            for item in await GradeMeasuring.measure(clips, at: [0.5]) {
                guard let frame = item.frames.first else { continue }
                let after = GradeRenderer.image(frame, grades: [item.clip.grade, item.clip.takesVideoGrade ? video : nil], luts: luts)
                tiles.append(.init(label: item.clip.id, images: [frame, after ?? frame]))
            }
            lines = ["before | after: \(tiles.map(\.label).joined(separator: ", "))"]
            if all > clips.count { lines.append("\(all - clips.count) more clips not shown; name them to see them") }
        }
        let url = projectDir.appendingPathComponent("derived/agent-grade.png")
        try GradeSheet.write(tiles, to: url)
        return (url, [url.path] + lines)
    }
}
