import AppKit
import EditDayPipeline
import Foundation

extension AppModel {
    /// Packs a project away. It takes minutes, so other projects stay usable; the top bar shows progress and a cancel button.
    func archive(_ entry: ProjectListing) {
        guard archiving == nil, readyForImport() else { return }
        if let project, project.directory.path == entry.path {
            guard project.voice.isBusy != true, !project.agents.working, project.activeWork.isEmpty,
                  !project.youtubePublish.busy, !project.instagramPublish.busy, !project.tiktokPublish.busy else {
                errorMessage = "Wait for the work in this project to finish, or stop it, before archiving."
                return
            }
        }
        archiving = entry.path
        let paths = paths, directory = URL(fileURLWithPath: entry.path, isDirectory: true)
        let started = Mutable<Task<ArchiveSummary, any Error>?>(nil)
        let job = work.begin("Archiving “\(entry.title)”", fraction: 0) { started.cancelled = true; started.value?.cancel() }
        let report = work.stepReporter(job)
        Task {
            let wasOpen = await closeProject(at: entry.path)
            let task = Task.detached {
                try await ArchiveProject(paths: paths).run(directory: directory, expectedID: entry.projectId) { step, done in
                    switch step {
                    case .compressing: report("Archiving: compressing footage", done)
                    case .packing: report("Archiving: packing", 0)
                    case .checking: report("Archiving: checking", 0)
                    }
                }
            }
            started.value = task
            if started.cancelled { task.cancel() }
            let result = await task.result
            work.end(job)
            archiving = nil
            await refreshLibrary()
            switch result {
            case .success(let summary):
                archiveReport = Self.report(summary, title: entry.title)
            case .failure(let error):
                if wasOpen, project == nil, FileManager.default.fileExists(atPath: directory.path) { open(directory) }
                if !(error is CancellationError) { errorMessage = (error as? PipelineError)?.message ?? error.localizedDescription }
            }
        }
    }

    func unpack(_ archive: ArchivedProject) {
        guard restoringArchive == nil else { return }
        restoringArchive = archive.id
        let paths = paths
        let job = work.begin("Restoring “\(archive.title)”")
        Task {
            let result = await Task.detached { try await RestoreArchive(paths: paths).run(archive.file) }.result
            work.end(job)
            restoringArchive = nil
            await refreshLibrary()
            switch result {
            case .success(let directory): open(directory)
            case .failure(let error): errorMessage = (error as? PipelineError)?.message ?? error.localizedDescription
            }
        }
    }

    static func report(_ summary: ArchiveSummary, title: String) -> String {
        let size = { (bytes: Int64) in bytes.formatted(.byteCount(style: .file)) }
        var text = "“\(title)” is archived: \(size(summary.originalBytes)) became \(size(summary.archiveBytes)). The original is in the Trash."
        if summary.untouched > 0 {
            text += " \(summary.untouched) recording\(summary.untouched == 1 ? " was" : "s were") kept as recorded."
        }
        return text
    }
}

/// Lets the cancel button reach a task that starts after the button is there.
@MainActor private final class Mutable<Value> {
    var value: Value
    var cancelled = false
    init(_ value: Value) { self.value = value }
}
