import EditDayCore
import EditDayPipeline

extension ProjectModel {
    func applySection(_ section: CompositionSection) {
        playback.pause()
        Task { [base] in
            _ = await commit { session throws(PipelineError) in
                try await session.applySection(section, expected: base)
            }
        }
    }

    func cutoutWholeVideo() {
        playback.pause()
        Task { [base] in
            _ = await commit { session throws(PipelineError) in
                try await session.cutoutWholeVideo(expected: base)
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

    /// One in-flight job per editor. If a change arrives, check the latest project on completion.
    func prepareSectionMattesIfNeeded() {
        guard sectionPreparationEnabled, !preparingSectionMattes, sectionPreparationBase != base else { return }
        sectionPreparationBase = base
        sectionMatteError = nil
        guard content.timeline.compositionSections.contains(where: { $0.mode == .cutout }) else { return }
        preparingSectionMattes = true
        Task { [weak self, directory, base] in
            let failure: String?
            do throws(PipelineError) {
                try await EditDayPipeline.prepareSectionMattes(projectDir: directory)
                failure = nil
            } catch {
                failure = error.message
            }
            guard let self, sectionPreparationEnabled else { return }
            preparingSectionMattes = false
            guard self.base == base else {
                prepareSectionMattesIfNeeded()
                return
            }
            sectionMatteError = failure
            if failure == nil { playback.rebuild(session: session, debounce: false) }
        }
    }
}
