import EditDayCore
import EditDayMedia
import Foundation

/// Preview-only source substitution. RenderProject continues to use the original RenderInputs.
public struct PreviewProxies: Sendable {
    private let store: PreviewProxyStore

    public init(projectDir: URL) {
        store = PreviewProxyStore(directory: projectDir.appendingPathComponent("derived/preview-proxies", isDirectory: true))
    }

    public func sources(for inputs: RenderInputs) -> [String: URL] {
        var sources = inputs.sources
        for source in inputs.project.sources {
            if let original = sources[source.id], let proxy = store.existing(source, original: original) {
                sources[source.id] = proxy
            }
        }
        return sources
    }

    public func generate(_ source: Source, original: URL,
                         progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> URL {
        do { return try await store.generate(source, original: original, progress: progress) }
        catch {
            if Task.isCancelled { throw .user("Preview proxy creation cancelled.") }
            if case PreviewProxyError.incompatible(let reason) = error {
                throw .user("Preview proxy was not used. \(reason) The original remains available.")
            }
            throw .user("Could not create a compatible preview proxy. The original remains available.")
        }
    }
}
