import EditDayCore
import EditDayGraphics
import Foundation

/// One part of a style each, on a project that is not saved yet. A part throws when it cannot be done.
extension ApplyStyle {
    func cut(_ project: inout Project, _ pacing: StylePacing?, _ words: WordTranscript?, deaf: String?, _ dir: URL,
             _ report: inout StyleReport, _ progress: Progress?) async throws(PipelineError) {
        if let deaf { throw .user("nothing was cut because the speech could not be heard: \(deaf)") }
        guard let words, !words.words.isEmpty else { throw .user("nothing was cut because there is no transcript; run eday transcribe") }
        progress?("Cutting", nil)
        let plan = try await roughcut.plan(project, transcript: words, pacing: pacing, projectDir: dir), summary = plan.summary
        guard !plan.project.cuts.isEmpty else { throw .user("nothing was cut because nobody speaks") }
        project = plan.project
        var line = "\(counted(summary.cuts, "clip")), \(Format.number(summary.removedSeconds, 1)) s of pauses and retakes cut"
        if summary.retakes > 0 { line += ", \(counted(summary.retakes, "retake")) among them" }
        let notes = [pacing == nil ? "the style says nothing about pacing, so calmly" : nil, RoughcutSummary.overlayNote(summary.removedOverlays)].compactMap { $0 }
        report.did(.pacing, line, note: notes.isEmpty ? nil : notes.joined(separator: "; "))
    }

    func reshape(_ project: inout Project, _ format: StyleFormat?, _ dir: URL, _ report: inout StyleReport, _ pictures: inout Redraw) throws(PipelineError) {
        guard let edit = format?.edit else { return }
        let old = project.format
        let change = project.change(edit, platforms: try ProjectSession.platforms()) { MotionPieces.adapts($0, projectDir: dir) }
        pictures.ids += change.redrawn + change.fitted
        report.did(.format, AgentEdits.line(project.format) + (project.format == old ? " already" : ""))
    }

    // MARK: - Picture

    func frame(_ project: inout Project, _ framing: StyleFraming?, _ dir: URL, _ report: inout StyleReport, _ progress: Progress?) async throws(PipelineError) {
        guard let framing else { return }
        var done: [String] = [], notes: [String] = []
        let finding: @Sendable (Double) -> Void = { progress?("Finding faces", $0) }
        if let picture = framing.picture, [StyleFraming.face, StyleFraming.fit, StyleFraming.middle].contains(picture) {
            let inputs = try RenderInputs.load(project: project, projectDir: dir)
            var result = FaceFramingResult(snapshot: ProjectSnapshot(project: project, digest: "", modified: .distantPast)), following = Set<String>()
            if picture == StyleFraming.face {
                do throws(PipelineError) {
                    following = Set(try await ProjectSession.followable(project.cuts, inputs, &result, progress: finding).map(\.id))
                    if following.isEmpty, result.nobody.isEmpty { notes.append("the picture has the shape of the video, so there is nothing to follow") }
                    if !result.nobody.isEmpty { notes.append("no face found in \(counted(result.nobody.count, "clip")), so the middle shows") }
                } catch {
                    if Task.isCancelled { throw error }
                    notes.append("faces were not found: \(error.message)")
                }
                if !following.isEmpty { done.append("face followed in \(counted(following.count, "clip"))") }
            }
            var whole = 0
            for i in project.cuts.indices {
                let cut = project.cuts[i], fills = FaceFraming.fills(cut.source, cut.orientation, inputs, measured: true) == true
                let fits = picture == StyleFraming.fit && !fills
                if fits { whole += 1 }
                project.cuts[i] = ClipPictureChange(fits: fits, blur: fits ? framing.backdrop?.blur ?? 0 : nil).applied(to: cut)
                if !fits { project.cuts[i].crop = Crop.following(following.contains(cut.id), project.cuts[i].crop) }
            }
            if picture == StyleFraming.fit {
                if whole > 0 { done.append("\(counted(whole, "clip")) shown whole" + (framing.backdrop == nil ? "" : " on a blurred background")) }
                else { notes.append("the picture has the shape of the video, so it fills it") }
            }
            if picture == StyleFraming.middle { done.append("middle of the picture") }
        }
        if let scale = framing.scale, scale.isFinite, (0.1...4).contains(scale) {
            for i in project.cuts.indices { project.cuts[i] = ClipPictureChange(scale: scale).applied(to: project.cuts[i]) }
            done.append("\(Int((scale * 100).rounded())) % size")
        }
        report.did(.framing, done.isEmpty ? "as recorded" : done.joined(separator: ", "), note: notes.isEmpty ? nil : notes.joined(separator: "; "))
    }

    /// Clips that go closer, on the cuts and transitions as they are now.
    func punch(_ project: inout Project, _ framing: StyleFraming?, _ dir: URL, _ report: inout StyleReport, _ progress: Progress?) async throws(PipelineError) {
        let scale = framing?.punchInScale.map { min(PunchIn.range.upperBound, max(PunchIn.range.lowerBound, $0)) }
        let change: PunchInChange
        switch framing?.punchIn {
        case StyleFraming.alternate: change = .alternate(scale)
        case StyleFraming.all: change = .set(scale)
        case StyleFraming.none: change = .off
        default: return
        }
        let content = try SessionContent.load(project: project, projectDir: dir), start = PunchInResult(snapshot: ProjectSnapshot(project: project, digest: "", modified: .distantPast))
        let (next, result) = try await ProjectSession.punchIns(nil, change, on: content, start) { progress?("Finding faces", $0) }
        for i in project.cuts.indices {
            if let punch = next[project.cuts[i].id] { project.cuts[i].punchIn = punch }
        }
        if !result.closer.isEmpty { report.add(.framing, "\(counted(result.closer.count, "clip")) closer", note: result.remarks { counted($0.count, "clip") }.joined(separator: "; ")) }
    }

    func join(_ project: inout Project, _ style: StyleTransitions?, _ report: inout StyleReport) {
        guard let style else { return }
        let joins = project.clipJoins.filter(\.isJoin)
        guard style.every > 0, let transition = style.transition else {
            let gone = project.changeTransitions(into: nil) { _ in nil }
            return report.did(.transitions, "plain cuts" + (gone > 0 ? ", \(counted(gone, "transition")) taken out" : ""))
        }
        guard transition.kind.isKnown, ClipTransition.range.contains(transition.seconds) else {
            return report.skipped(.transitions, "this version has no transition \"\(transition.kind.rawValue)\"")
        }
        guard !joins.isEmpty else { return report.skipped(.transitions, "there are no two clips that touch") }
        let places = Set(joins.enumerated().filter { ($0.offset + 1) % style.every == 0 }.map(\.element.id))
        project.changeTransitions(into: nil) { _ in nil }
        project.changeTransitions(into: places) { _ in transition }
        guard !places.isEmpty else { return report.skipped(.transitions, "there are too few cuts for one in \(style.every)") }
        report.did(.transitions, "\(transition.kind.title) at \(places.count) of \(counted(joins.count, "cut"))")
    }

    // MARK: - Captions and overlays

    func caption(_ project: inout Project, _ look: CaptionDefault?, _ words: WordTranscript?, _ report: inout StyleReport) throws(PipelineError) {
        guard let look else { return }
        do { _ = try StyleLoader.load(name: look.preset) } catch { throw .user("there is no caption preset \"\(look.preset)\"") }
        look.apply(to: &project)
        // The look is one for 9:16.
        let zones = SafeZones(format: project.format, platforms: try ProjectSession.platforms())
        project.captions.centerY = zones.height(look.style.centerY, from: zones.vertical)
        var notes: [String] = []
        if !isInstalled(look.style.font) {
            project.captions.font = nil
            notes.append("the font \(look.style.font) is not installed, so the preset's is used")
        }
        if words?.words.isEmpty != false { notes.append("they show once there is a transcript") }
        report.did(.captions, look.preset == "default" ? "your caption look" : "\(look.preset) with your changes", note: notes.isEmpty ? nil : notes.joined(separator: "; "))
    }

    /// For overlays that come and go plainly. One with an animation or fade of its own keeps it.
    func overlay(_ project: inout Project, _ style: StyleOverlays?, _ report: inout StyleReport, _ pictures: inout Redraw) {
        guard let style else { return }
        guard !project.cutaways.isEmpty else { return report.skipped(.overlays, "there are no overlays yet; apply it again when there are") }
        var changed = 0
        for i in project.cutaways.indices {
            var item = project.cutaways[i]
            if item.animateIn == nil, item.animateOut == nil {
                func fits(_ animation: OverlayAnimation?, _ end: OverlayEnd) -> OverlayAnimation? { TextCard.allows(animation?.kind, end, on: item) ? animation : nil }
                (item.animateIn, item.animateOut) = (fits(style.animateIn, .in), fits(style.animateOut, .out))
            }
            if item.fades == nil, style.fades?.isValid == true { item.fades = style.fades }
            guard item != project.cutaways[i] else { continue }
            project.cutaways[i] = item
            changed += 1
            // Text cards leave out their own fade then.
            if item.kind == .motion, !pictures.ids.contains(item.id) { pictures.ids.append(item.id) }
        }
        changed > 0 ? report.did(.overlays, "\(counted(changed, "overlay")) animated") : report.skipped(.overlays, "all overlays have their own")
    }

    // MARK: - Color and sound

    func color(_ project: inout Project, _ grade: ColorAdjust?, _ dir: URL, _ report: inout StyleReport) throws(PipelineError) {
        guard let grade else { return }
        try StyleLibrary.carryFiles(of: grade, from: StyleLibrary(paths: paths).folder, to: dir)
        project.grade = grade
        report.did(.color, grade.look.map { "look \($0.name)" } ?? "your grade")
    }

    func sound(_ project: inout Project, _ audio: StyleAudio?, _ report: inout StyleReport) {
        guard let audio else { return }
        var mix = audio.applied(to: project.audioMix), lowered = 0
        for i in mix.tracks.indices where audio.duck?.isValid == true && !mix.tracks[i].isVoice && mix.tracks[i].duck == nil {
            mix.tracks[i].duck = audio.duck
            lowered += 1
        }
        if project.audioMix != nil || mix != ProjectAudio() { project.audioMix = mix }
        var done = [mix.camera.gainDB == 0 ? nil : "camera \(Format.number(mix.camera.gainDB, 1)) dB", mix.loudness.map { "\(Format.number($0, 1)) LUFS" }].compactMap { $0 }
        if lowered > 0 { done.append("\(counted(lowered, "track")) lower under speech") }
        report.did(.audio, done.isEmpty ? "sound settings" : done.joined(separator: ", "),
                   note: audio.duck != nil && !mix.tracks.contains { !$0.isVoice } ? "there is no music yet to lower under speech" : nil)
    }
}

extension StyleReport {
    /// More about a part that is in the report already.
    mutating func add(_ part: StylePart, _ text: String?, note: String?) {
        guard let i = items.lastIndex(where: { $0.part == part }) else { return }
        if let text { items[i].applied = items[i].applied.map { $0 == "as recorded" ? text : $0 + ", " + text } ?? text }
        if let note, !note.isEmpty { items[i].note = items[i].note.map { $0 + "; " + note } ?? note }
    }
}
