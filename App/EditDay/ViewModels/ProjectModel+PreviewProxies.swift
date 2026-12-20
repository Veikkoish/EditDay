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
        previewProxyTask = Task { [weak self] in
            defer {
                self?.previewProxyBusy = false
                self?.previewProxyTask = nil
            }
            do throws(PipelineError) {
                _ = try await proxies.generate(source, original: original)
                guard let self, !Task.isCancelled else { return }
                self.statusLine = "Preview proxy ready."
                self.setPreviewProxies(true)
            } catch {
                if !Task.isCancelled { self?.errorMessage = error.message }
            }
        }
    }

    func cancelPreviewProxy() { previewProxyTask?.cancel() }
}
