import EditDayCore
import EditDayVision
import Foundation

extension RenderTimeline {
    var sectionMatteSources: Set<String> {
        let sections = compositionSections.filter { $0.mode == .cutout }
        guard !sections.isEmpty else { return [] }
        return Set(segments.compactMap { clip in
            sections.contains {
                Double($0.startMs) < clip.outputEnd * 1000 && Double($0.endMs) > clip.outputStart * 1000
            } ? clip.sourceId : nil
        })
    }

    func requireMattes(_ mattes: [String: URL], notes: [String]) throws(PipelineError) {
        let missing = sectionMatteSources.subtracting(mattes.keys)
        guard missing.isEmpty else {
            throw .user("Could not prepare cutout for \(missing.sorted().joined(separator: ", ")). "
                        + notes.joined(separator: " "))
        }
    }
}

/// Called by the live editor only. Snapshots and frame reads never start segmentation.
public func prepareSectionMattes(projectDir: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) {
    let inputs = try RenderInputs.load(projectDir: projectDir)
    guard !inputs.timeline.sectionMatteSources.isEmpty else { return }
    let result = try await MatteCache.ensure(inputs, projectDir: projectDir, fraction: progress)
    try inputs.timeline.requireMattes(result.mattes, notes: result.notes)
}

/// A simultaneous preview and render can share Vision work. Cancel the writer only
/// when its last consumer goes away. A later subscriber gets a fresh job.
actor MatteJobs {
    static let shared = MatteJobs()
    private struct Job {
        var consumers: Set<UUID>
        let task: Task<Result<MatteReport, VisionError>, Never>
    }
    private var jobs: [URL: Job] = [:]

    func generate(source: URL, to url: URL, progress: (@Sendable (Double) -> Void)?) async throws(VisionError) -> MatteReport {
        let id = UUID()
        let key = url.standardizedFileURL
        let task: Task<Result<MatteReport, VisionError>, Never>
        if let existing = jobs[key] {
            task = existing.task
            jobs[key]?.consumers.insert(id)
        } else {
            task = Task {
                do throws(VisionError) {
                    return .success(try await PersonMatte.generate(source: source, to: url,
                                                                   level: MatteCache.level, progress: progress))
                } catch { return .failure(error) }
            }
            jobs[key] = Job(consumers: [id], task: task)
        }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.release(key, id) }
        }
        release(key, id)
        return try result.get()
    }

    private func release(_ key: URL, _ id: UUID) {
        guard jobs[key]?.consumers.remove(id) != nil else { return }
        if jobs[key]?.consumers.isEmpty == true {
            jobs.removeValue(forKey: key)?.task.cancel()
        }
    }
}
