import EditDayCore
import EditDayPipeline

extension ProjectModel {
    func applySection(_ section: CompositionSection) {
        playback.pause()
        // The first cutout asks for one; changing something else does not start a stopped one again.
        if section.mode == .cutout, !usesCutout { setCutoutPaused(false) }
        Task { [base] in
            _ = await commit { session throws(PipelineError) in
                try await session.applySection(section, expected: base)
            }
        }
    }

    func cutoutWholeVideo() {
        playback.pause()
        setCutoutPaused(false)
        Task { [base] in
            _ = await commit { session throws(PipelineError) in
                try await session.cutoutWholeVideo(expected: base)
            }
        }
    }

    func setBackground(cutout: Bool, _ range: Range<Int>) {
        playback.pause()
        if cutout { setCutoutPaused(false) }
        Task { [base] in
            _ = await commit { session throws(PipelineError) in
                try await session.setBackground(cutout: cutout, startMs: range.lowerBound, endMs: range.upperBound, expected: base)
            }
        }
    }

    func clearSection(startMs: Int, endMs: Int) {
        playback.pause()
        Task { [base] in
            _ = await commit { session throws(PipelineError) in
                try await session.clearSection(startMs: startMs, endMs: endMs, expected: base)
            }
        }
    }

    var usesCutout: Bool { content.timeline.compositionSections.contains { $0.mode == .cutout } }
    /// The cutout was stopped, so the preview shows the picture as recorded.
    var cutoutPaused: Bool { usesCutout && timeline.trackState.cutoutPaused && !preparingSectionMattes }

    private func setCutoutPaused(_ paused: Bool) {
        guard timeline.trackState.cutoutPaused != paused else { return }
        timeline.trackState.cutoutPaused = paused
        timeline.saveTrackState()
    }

    /// Stops it for good: it does not start again with the next edit or launch, until `prepareCutout`.
    func stopCutout() {
        guard preparingSectionMattes else { return }
        setCutoutPaused(true)
        sectionPreparation?.cancel()
    }

    func prepareCutout() {
        setCutoutPaused(false)
        sectionPreparationBase = nil
        prepareSectionMattesIfNeeded()
    }

    /// One in-flight job per editor. If a change arrives, check the latest project on completion.
    func prepareSectionMattesIfNeeded() {
        guard sectionPreparationEnabled, !preparingSectionMattes, !timeline.trackState.cutoutPaused, sectionPreparationBase != base else { return }
        sectionPreparationBase = base
        sectionMatteError = nil
        guard usesCutout else { return }
        preparingSectionMattes = true
        let job = work.begin("Cutting out person", fraction: 0) { [weak self] in self?.stopCutout() }
        let report = work.reporter(job)
        sectionPreparation = Task { [weak self, directory, base] in
            let failure: String?
            do throws(PipelineError) {
                try await EditDayPipeline.prepareSectionMattes(projectDir: directory, progress: report)
                failure = nil
            } catch {
                failure = error.message
            }
            self?.work.end(job)
            guard let self, sectionPreparationEnabled else { return }
            preparingSectionMattes = false
            sectionPreparation = nil
            if timeline.trackState.cutoutPaused {
                sectionPreparationBase = nil
                return
            }
            guard self.base == base else {
                prepareSectionMattesIfNeeded()
                return
            }
            sectionMatteError = failure
            if failure == nil { playback.rebuild(session: session, debounce: false) }
        }
    }
}
