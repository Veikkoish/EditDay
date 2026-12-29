import EditDayCore
import EditDayPipeline
import Foundation

/// Transcript, caption and history edits of an open project. Split out of `ProjectModel.swift` (no behavior change).
extension ProjectModel {
    /// Restyles every caption: one strict edit on the base the UI shows. Clicks while one is running are dropped,
    /// so a fast second click never races a stale base.
    func setCaptionStyle(_ edit: CaptionStyleEdit) {
        guard !captionStyleBusy else { return }
        captionStyleBusy = true
        let base = base
        Task {
            defer { captionStyleBusy = false }
            _ = await commit { session throws(PipelineError) in
                try await session.setCaptionStyle(edit, base: base)
            }
        }
    }

    /// Marks words of a caption as keywords (`places` index `SessionContent.captionWords`, nil = all), strict on the base the UI shows.
    func setKeywords(_ on: Bool, caption item: CaptionItem, places: Set<Int>?) {
        guard !captionStyleBusy, content.timeline.captions.indices.contains(item.id) else { return }
        captionStyleBusy = true
        let base = base, id = content.timeline.captions[item.id].id
        Task {
            defer { captionStyleBusy = false }
            _ = await commit { session throws(PipelineError) in
                try await session.setKeywords(on, caption: id, places: places, expected: base)
            }
        }
    }

    // MARK: - Word text

    func beginWordEdit(_ index: Int) {
        guard editingWord == nil, content.transcript.indices.contains(index) else { return }
        playback.pause()
        editingWord = WordEdit(index: index, base: base, wordsDigest: content.wordsDigest)
    }

    /// Ends the edit of word `index`; `text` nil cancels. Only the first call per edit does anything.
    func endWordEdit(_ index: Int, text: String?) {
        guard let edit = editingWord, edit.index == index else { return }
        editingWord = nil
        guard let text, content.transcript.indices.contains(index) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != content.transcript[index].text else { return }
        pendingWordEdits += 1
        Task {
            defer { pendingWordEdits -= 1 }
            do throws(PipelineError) { _ = try await session.setWordText(index, text: trimmed, wordsDigest: edit.wordsDigest, expected: edit.base) }
            catch { errorMessage = error.message }
        }
    }

    // MARK: - Edits

    func cutSelection() {
        guard let range = selection else { return }
        selection = nil
        let digest = content.wordsDigest
        perform { s throws(PipelineError) in try await s.removeWords(range, wordsDigest: digest) }
    }

    func restoreSelection() {
        guard let range = selection else { return }
        selection = nil
        restore(range)
    }

    func restore(_ range: ClosedRange<Int>) {
        let digest = content.wordsDigest
        perform { s throws(PipelineError) in try await s.restoreWords(range, wordsDigest: digest) }
    }

    /// What the UI is showing for grouped card `card` right now; the session refuses the edit if it changed.
    func captionTarget(_ item: CaptionItem) -> CaptionTarget? {
        let card = item.card
        guard content.timeline.captions.indices.contains(item.id) else { return nil }
        let resolved = content.timeline.captions[item.id]
        if resolved.isManual {
            return CaptionTarget(card: card, manualID: resolved.id, base: base, wordsDigest: content.wordsDigest,
                                 start: item.outputStart, end: item.outputEnd)
        }
        let cards = content.inputs.detailed.cards
        guard cards.indices.contains(card) else { return nil }
        return CaptionTarget(card: card, base: base, wordsDigest: content.wordsDigest, start: cards[card].start, end: cards[card].end)
    }

    func showCaption(_ hidden: HiddenCaption) {
        if let id = hidden.manualID {
            timeline.setOff([.manualCaption(id)], off: false, name: "a caption")
            return
        }
        let cards = content.inputs.detailed.cards
        guard cards.indices.contains(hidden.card) else { return }
        let card = cards[hidden.card]
        setCaption(CaptionTarget(card: hidden.card, base: base, wordsDigest: content.wordsDigest, start: card.start, end: card.end), text: nil)
    }

    func setCaption(_ target: CaptionTarget?, text: String?) {
        editingCaption = nil
        guard let target else {
            errorMessage = "the captions changed; nothing was changed, try again"
            return
        }
        if let id = target.manualID, let base = target.base, let text {
            timeline.commit { session throws(PipelineError) in
                try await session.setManualCaptionText(id: id, text: text, base: base)
            }
            return
        }
        perform { s throws(PipelineError) in
            try await s.setCaptionText(card: target.card, text: text, wordsDigest: target.wordsDigest,
                                       start: target.start, end: target.end, expected: target.base)
        }
    }

    /// Keep the field open until the submitted draft has been saved.
    func submitCaption(_ target: CaptionTarget?, text: String) async -> Bool {
        guard let target else { errorMessage = "The captions changed. Try editing again."; return false }
        return await commit { session throws(PipelineError) in
            if let translation = target.translation, let base = target.base {
                return try await session.setTranslations([translation.unit: text], language: translation.language, wordsDigest: target.wordsDigest, expected: base)
            }
            if let id = target.manualID, let base = target.base {
                return try await session.setManualCaptionText(id: id, text: text, base: base)
            }
            return try await session.setCaptionText(card: target.card, text: text, wordsDigest: target.wordsDigest,
                                                    start: target.start, end: target.end, expected: target.base)
        }
    }

    func editCurrentCaption() {
        guard let c = caption(at: playback.time) else { return }
        playback.pause()
        bottomTab = .captions
        editingCaption = c.id
    }

    /// Opens Text > Captions > Style.
    func showCaptionStyle() {
        bottomTab = .captions
        captionStyleOpen = true
    }

    func undo() { playback.holdPlayhead(); perform { s throws(PipelineError) in try await s.undo() } }
    func redo() { playback.holdPlayhead(); perform { s throws(PipelineError) in try await s.redo() } }

    func revert(before entry: ProjectStore.Activity) {
        let target = entry.version - 1
        guard target >= 0 else { return }
        perform { s throws(PipelineError) in try await s.revert(to: target) }
    }

    func perform(
        _ operation: @escaping @Sendable (ProjectSession) async throws(PipelineError) -> ProjectSnapshot
    ) {
        let session = session
        Task {
            do throws(PipelineError) {
                _ = try await operation(session)
            } catch {
                errorMessage = error.message
            }
        }
    }

    func generateCaptions() {
        guard workflowProgress == nil else { return }
        let dir = directory
        workflowProgress = "Generating captions…"
        let job = work.begin("Generating captions")
        Task {
            let failure = await Task.detached { () -> String? in
                do throws(PipelineError) {
                    _ = try GenerateCaptions().run(projectDir: dir)
                    return nil
                } catch { return error.message }
            }.value
            _ = await session.reload()
            await sync()
            workflowProgress = nil
            work.end(job)
            if let failure { errorMessage = failure }
        }
    }

    /// Untouched footage is transcribed whole, ready for a rough cut; anything else as the timeline sounds now.
    var transcribesTimeline: Bool {
        let project = content.inputs.project
        return !project.canStartAutomaticEdit || project.transcript != nil || !content.transcript.isEmpty
            || project.audioMix?.tracks.isEmpty == false
    }

    /// Untouched footage, or a timeline whose own sound was transcribed (several recordings, or an edit already begun).
    var canRoughCut: Bool {
        guard let words = content.inputs.words, !words.words.isEmpty else { return false }
        return content.inputs.project.canStartAutomaticEdit || words.followsTimeline
    }

    func runLocalWorkflow(transcribe: Bool) {
        guard workflowProgress == nil else { return }
        let paths = paths, dir = directory, project = content.inputs.project, digest = content.wordsDigest
        let timeline = transcribesTimeline, before = base
        workflowProgress = !transcribe ? "Planning rough cut…" : timeline ? "Transcribing the timeline…" : "Transcribing locally…"
        var stop: (() -> Void)?
        var stopped = false
        let job = work.begin(transcribe ? "Transcribing" : "Planning rough cut", fraction: transcribe ? 0 : nil,
                             cancel: transcribe ? { stopped = true; stop?() } : nil)
        let report = work.reporter(job)
        let worker = Task.detached { () -> (String?, Int) in
            do throws(PipelineError) {
                var gone = 0
                if transcribe, timeline {
                    _ = try await Transcribe(paths: paths).runTimeline(engine: "whisper", projectDir: dir, progress: report)
                } else if transcribe {
                    _ = try await Transcribe(paths: paths).run(projectDir: dir, initialProject: project, progress: report)
                } else {
                    gone = try await PlanRoughcut(paths: paths).run(
                        projectDir: dir, initialProject: project, wordsDigest: digest).removedOverlays.count
                }
                return (nil, gone)
            } catch { return (error.message, 0) }
        }
        stop = { worker.cancel() }
        Task {
            let (failure, gone) = await worker.value
            _ = await session.reload()
            await sync()
            workflowProgress = nil
            work.end(job)
            if let failure {
                if stopped { statusLine = "Transcription cancelled" } else { errorMessage = failure }
            } else if !transcribe {
                statusLine = base == before ? "No pauses or retakes to cut." : "Pauses and retakes cut\(gone == 0 ? "" : ", with \(counted(gone, "overlay")) on them"). ⌘Z undoes it."
            }
        }
    }
}
