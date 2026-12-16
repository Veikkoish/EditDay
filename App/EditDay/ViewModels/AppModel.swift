import AppKit
import EditDayCore
import EditDayPipeline
import Foundation
import Observation

/// App-wide state: the project library, the open project, imports.
@MainActor @Observable
final class AppModel {
    let paths = EditDayPaths()
    private(set) var projects: [ProjectListing] = []
    private(set) var project: ProjectModel?
    private(set) var importing = false
    var errorMessage: String?
    var showNewProject = false

    @ObservationIgnored private var openGeneration = 0

    func start() async {
        await refreshLibrary()
        if project == nil, let active = projects.first(where: \.isActive) {
            open(URL(fileURLWithPath: active.path, isDirectory: true))
        }
    }

    func refreshLibrary() async {
        let paths = paths
        let result: Result<[ProjectListing], PipelineError> = await Task.detached {
            Result { () throws(PipelineError) in try ProjectLibrary.list(paths: paths) }
        }.value
        switch result {
        case .success(let list): projects = list
        case .failure(let error): errorMessage = error.message
        }
    }

    func open(_ directory: URL) {
        let dir = directory.standardizedFileURL
        if project?.directory.path == dir.path {
            openGeneration += 1  // cancels an open of another project that is still loading
            return
        }
        openGeneration += 1
        let mine = openGeneration
        let paths = paths
        Task {
            do throws(PipelineError) {
                let model = try await ProjectModel.open(dir, paths: paths, live: true)
                guard mine == openGeneration else { model.close(); return }
                project?.close()
                project = model
                let marked: PipelineError? = await Task.detached {
                    do throws(PipelineError) {
                        try ProjectLibrary.setActive(dir, paths: paths)
                        return nil
                    } catch { return error }
                }.value
                if let marked { errorMessage = marked.message }
                await refreshLibrary()
            } catch {
                errorMessage = error.message
            }
        }
    }

    func newProject(name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let paths = paths
        Task {
            let result: Result<NewProjectSummary, PipelineError> = await Task.detached {
                Result { () throws(PipelineError) in try NewProject(paths: paths).run(name: name) }
            }.value
            switch result {
            case .success(let summary): open(URL(fileURLWithPath: summary.path, isDirectory: true))
            case .failure(let error): errorMessage = error.message
            }
        }
    }

    /// Drop / paste import. Media is copied into the project (an APFS clone where possible), so the project
    /// keeps working if the user moves the original; originals are never moved or deleted.
    func importFiles(_ urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        guard !importing else { errorMessage = "An import is already running."; return }
        importing = true
        let paths = paths, dir = project?.directory
        Task {
            let result: Result<ImportSummary, PipelineError> = await Task.detached {
                do throws(PipelineError) {
                    return .success(try await ImportFiles(paths: paths).run(files: files, projectDir: dir, copy: true))
                } catch {
                    return .failure(error)
                }
            }.value
            importing = false
            switch result {
            case .success(let summary):
                if !summary.skipped.isEmpty { errorMessage = summary.humanLines.joined(separator: "\n") }
                open(URL(fileURLWithPath: summary.projectDir, isDirectory: true))
                await refreshLibrary()
            case .failure(let error):
                errorMessage = error == .noActiveProject
                    ? "Open a project first, or drop a video to create one." : error.message
            }
        }
    }

    func pasteFiles() -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
              !urls.isEmpty else { return false }
        importFiles(urls)
        return true
    }
}
