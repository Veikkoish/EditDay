import EditDayCore
import EditDayPipeline

extension ProjectModel {
    func setPreviewProxies(_ enabled: Bool) {
        playback.useProxies = enabled
        playback.rebuild(session: session, debounce: false)
    }

    func createPreviewProxy(_ source: Source) {
        guard !previewProxyBusy, let original = content.inputs.sources[source.id] else { return }
        let proxies = PreviewProxies(projectDir: directory)
        previewProxyBusy = true
        let job = work.begin("Creating preview proxy", fraction: 0) { [weak self] in self?.cancelPreviewProxy() }
        let report = work.reporter(job)
        previewProxyTask = Task { [weak self] in
            defer {
                self?.previewProxyBusy = false
                self?.work.end(job)
                self?.previewProxyTask = nil
            }
            do throws(PipelineError) {
                _ = try await proxies.generate(source, original: original, progress: report)
                guard let self, !Task.isCancelled else { return }
                self.statusLine = "Preview proxy ready."
                self.setPreviewProxies(true)
            } catch {
                if !Task.isCancelled { self?.errorMessage = error.message }
            }
        }
    }

    func cancelPreviewProxy() { previewProxyTask?.cancel() }

    /// Plays one row of the Mixer alone; nil = everything.
    func hearOnly(_ solo: AudioSolo?) {
        guard playback.solo != solo else { return }
        playback.solo = solo
        playback.rebuild(session: session, debounce: false)
        // A muted voice has no enhanced sound yet.
        voiceEnhancer.makeMissing()
    }
}
