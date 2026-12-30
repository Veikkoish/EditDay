import AppKit
import EditDayCore
import EditDayPipeline
import Foundation
import Observation
import UniformTypeIdentifiers

/// App-wide state: the project library, the open project, imports.
@MainActor @Observable
final class AppModel {
    let paths = EditDayPaths()
    private(set) var projects: [ProjectListing] = []
    private(set) var archives: [ArchivedProject] = []
    /// Folder of the project being archived; it cannot be opened or changed meanwhile.
    var archiving: String?
    /// What an archive saved, until it is dismissed.
    var archiveReport: String?
    /// Archive being unpacked.
    var restoringArchive: String?
    private(set) var project: ProjectModel?
    private(set) var importing = false
    /// Heavy work that belongs to no open project yet (importing).
    let work = WorkTracker()
    @ObservationIgnored private(set) lazy var inbox = InboxModel(paths: paths)
    var errorMessage: String?
    var showNewProject = false
    /// A damaged project the user tried to open; asks whether to restore it.
    var restoreTarget: ProjectListing?
    var showShortcuts = false
    /// The user's ⌘0 choice for the library; nil = the default, open without a project and collapsed with one.
    private(set) var libraryPreference: Bool?
    var libraryOpen: Bool { libraryPreference ?? (project == nil) }

    func toggleLibrary() { libraryPreference = !libraryOpen }
    func setLibrary(open: Bool) { libraryPreference = open }

    @ObservationIgnored private var openGeneration = 0
    @ObservationIgnored private var uiState: UIStatePublisher?

    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var activation: Task<PipelineError?, Never>?
    private var creating = false
    private var opening = false

    func readyForImport() -> Bool {
        guard !creating, !opening else {
            errorMessage = "Wait for the project to open, then import your footage again."
            return false
        }
        guard !importing, project?.workflowProgress == nil else {
            errorMessage = "Wait for the current operation to finish before importing."
            return false
        }
        return true
    }

    var libraryWarning: String?

    func openProjectPicker() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Open Project"
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func importFootagePicker() {
        guard readyForImport() else { return }
        let panel = NSOpenPanel()
        if let path = UserDefaults.standard.string(forKey: "mediaBrowseFolder") {
            panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
        }
        panel.allowedContentTypes = [.movie, .mpeg4Audio, .image, .plainText]
        panel.allowsMultipleSelection = true
        panel.prompt = "Import Footage"
        if panel.runModal() == .OK { importFiles(panel.urls) }
    }

    func start() async {
        if uiState == nil {
            uiState = UIStatePublisher(app: self, paths: paths)
            uiState?.publish()
        }
        BlenderJobsModel.shared.start()
        let generation = openGeneration
        await migrateProjects()
        await refreshLibrary()
        // UI tests (and agents) launch with `--open-project <dir>` to skip the library.
        if let url = Self.launchProjectDirectory() {
            open(url)
            return
        }
        if generation == openGeneration, project == nil, let active = projects.first(where: \.isActive) {
            open(URL(fileURLWithPath: active.path, isDirectory: true))
        }
    }

    private func migrateProjects() async {
        let paths = paths
        let failure = await Task.detached { () -> PipelineError? in
            do throws(PipelineError) {
                try MigrateProjects(paths: paths).run()
                return nil
            } catch { return error }
        }.value
        if let failure { errorMessage = failure.message }
    }

    static func launchProjectDirectory(_ arguments: [String] = CommandLine.arguments) -> URL? {
        guard let flag = arguments.firstIndex(of: "--open-project"), flag + 1 < arguments.count else { return nil }
        return URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
    }

    func refreshLibrary() async {
        let paths = paths
        refreshGeneration += 1
        let mine = refreshGeneration
        let result: Result<(projects: [ProjectListing], warning: String?), PipelineError> = await Task.detached {
            Result { () throws(PipelineError) in try ProjectLibrary.discover(paths: paths) }
        }.value
        guard mine == refreshGeneration else { return }
        switch result {
        case .success(let list):
            projects = list.projects
            libraryWarning = list.warning
            archives = await Task.detached { (try? ProjectArchives.list(paths: paths)) ?? [] }.value
        case .failure(let error): errorMessage = error.message
        }
    }

    func open(_ directory: URL) {
        guard !creating, !importing, project?.workflowProgress == nil else {
            errorMessage = "Wait for the current operation to finish before switching projects."
            return
        }
        let dir = directory.standardizedFileURL
        guard archiving != dir.path else {
            errorMessage = "This project is being archived. Cancel that first to open it."
            return
        }
        guard project?.voice.isBusy != true || project?.directory.path == dir.path else {
            errorMessage = "Finish the voice-over before switching projects."
            return
        }
        if project?.directory.path == dir.path {
            openGeneration += 1  // cancels an open of another project that is still loading
            opening = false
            if let project {
                Task {
                    let read = await project.session.reload()
                    await project.sync()
                    if !read { restoreTarget = await Task.detached { ProjectLibrary.damaged(dir) }.value }
                }
            }
            return
        }
        openGeneration += 1
        opening = true
        let mine = openGeneration
        let paths = paths
        Task {
            do throws(PipelineError) {
                let model = try await ProjectModel.open(dir, paths: paths, live: true)
                guard mine == openGeneration else { model.close(); return }
                // Loading takes a moment, long enough to press Record.
                guard project?.voice.isBusy != true else {
                    model.close()
                    opening = false
                    errorMessage = "Finish the voice-over before switching projects."
                    return
                }
                project?.close()
                project = model
                libraryPreference = nil
                opening = false
                let previous = activation
                let save = Task.detached { () -> PipelineError? in
                    _ = await previous?.value
                    do throws(PipelineError) {
                        try ProjectLibrary.setActive(dir, paths: paths)
                        return nil
                    } catch { return error }
                }
                activation = save
                let marked = await save.value
                guard mine == openGeneration else { return }
                if let marked { errorMessage = marked.message }
                await refreshLibrary()
            } catch {
                guard mine == openGeneration else { return }
                let damaged = await Task.detached { ProjectLibrary.damaged(dir) }.value
                guard mine == openGeneration else { return }
                opening = false
                if let damaged { restoreTarget = damaged } else { errorMessage = error.message }
            }
        }
    }

    /// Brings a damaged project back from its history and opens it.
    func restore(_ entry: ProjectListing) {
        let directory = URL(fileURLWithPath: entry.path, isDirectory: true)
        Task {
            let failure = await Task.detached { () -> PipelineError? in
                do throws(PipelineError) {
                    try HistoryService(projectDir: directory).restoreDamaged(to: entry.restorable)
                    return nil
                } catch { return error }
            }.value
            if let failure { errorMessage = failure.message } else { open(directory) }
        }
    }

    func newProject(name: String, format: FormatEdit = FormatEdit(), language: SpeechLanguage? = nil) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !creating, !opening, !importing, project?.workflowProgress == nil else { return }
        creating = true
        openGeneration += 1
        let paths = paths
        let style = UserDefaults.standard.string(forKey: "defaultCaptionStyle") ?? "default"
        let captionDefault = UserDefaults.standard.data(forKey: "customCaptionDefault")
            .flatMap { try? JSONDecoder().decode(CaptionDefault.self, from: $0) }
        let cameraGain = UserDefaults.standard.object(forKey: "defaultCameraGainDB") as? Double
        Task {
            _ = await activation?.value
            let result: Result<NewProjectSummary, PipelineError> = await Task.detached {
                Result { () throws(PipelineError) in
                    try NewProject(paths: paths).run(name: name, format: format, style: style, captionDefault: captionDefault,
                                                     cameraGainDB: cameraGain, language: language)
                }
            }.value
            creating = false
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
        guard readyForImport() else { return }
        openGeneration += 1
        importing = true
        let job = work.begin("Reading footage", fraction: 0)
        let report = work.stepReporter(job)
        let paths = paths, dir = project?.directory
        Task {
            _ = await activation?.value
            let result: Result<ImportSummary, PipelineError> = await Task.detached {
                do throws(PipelineError) {
                    return .success(try await ImportFiles(paths: paths).run(files: files, projectDir: dir, copy: true) { step, done in
                        report(step == .reading ? "Reading footage" : "Copying footage", done)
                    })
                } catch {
                    return .failure(error)
                }
            }.value
            importing = false
            work.end(job)
            switch result {
            case .success(let summary):
                project?.bottomTab = .transcript
                if !summary.skipped.isEmpty { errorMessage = summary.humanLines.joined(separator: "\n") }
                open(URL(fileURLWithPath: summary.projectDir, isDirectory: true))
                await refreshLibrary()
            case .failure(let error):
                errorMessage = error == .noActiveProject
                    ? "Open a project first, or drop a video to create one." : error.message
            }
        }
    }

    /// Closes the project in `path` once everything typed is saved. True if it was open.
    func closeProject(at path: String) async -> Bool {
        guard let closing = project, closing.directory.path == path else { return false }
        openGeneration += 1
        project = nil
        closing.close()
        _ = await activation?.value
        await closing.finishDraftSaves()
        await closing.images.stopDownload()
        return true
    }

    func startWorkflow(_ model: ProjectModel, transcribe: Bool) {
        guard project === model, !creating, !opening, !importing else { return }
        openGeneration += 1
        model.runLocalWorkflow(transcribe: transcribe)
    }

    func pasteFiles() -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
              !urls.isEmpty else { return false }
        importFiles(urls)
        return true
    }
}

extension AppModel {
    enum LibraryAction: Sendable { case rename(String), duplicate, delete }

    func manage(_ entry: ProjectListing, action: LibraryAction) {
        guard readyForImport() else { return }
        guard archiving != entry.path else { errorMessage = "This project is being archived."; return }
        if let project, project.directory.path == entry.path,
           project.renderProgress != nil || project.youtubePublish.busy || project.instagramPublish.busy || project.tiktokPublish.busy {
            errorMessage = "Wait for export or publishing to finish before changing this project."
            return
        }
        if project?.directory.path == entry.path, project?.voice.isBusy == true {
            switch action {
            case .rename: errorMessage = "Stop the voice recording before renaming this project."; return
            case .delete: errorMessage = "Stop the voice recording before deleting this project."; return
            case .duplicate: break
            }
        }
        if project?.directory.path == entry.path, project?.agents.working == true {
            switch action {
            case .rename: errorMessage = "Stop the agent before renaming this project."; return
            case .delete: errorMessage = "Stop the agent before deleting this project."; return
            case .duplicate: break
            }
        }
        creating = true
        let paths = paths
        let directory = URL(fileURLWithPath: entry.path, isDirectory: true)
        // The folder moves on rename, so an open project is closed first and reopened afterwards.
        var reopen: URL?
        var closing: ProjectModel?
        if case .rename = action, project?.directory.path == entry.path {
            openGeneration += 1
            closing = project
            project?.close()
            project = nil
            reopen = directory
        }
        Task {
            _ = await activation?.value
            await closing?.finishDraftSaves()
            if let open = closing ?? (project?.directory.path == entry.path ? project : nil) { await open.images.stopDownload() }
            do {
                let copy = try await Task.detached { () throws -> URL? in
                    let store = ProjectStore(directory: directory)
                    let snapshot = try store.load()
                    guard snapshot.id == entry.projectId else { throw CocoaError(.fileReadUnknown) }
                    switch action {
                    case .rename(let name):
                        return try RenameProject(paths: paths).run(directory: directory, title: name)
                    case .delete:
                        try FileManager.default.trashItem(at: directory, resultingItemURL: nil)
                        try ActiveProject.forget(directory, paths: paths)
                    case .duplicate:
                        return try store.duplicate(expectedID: entry.projectId)
                    }
                    return nil
                }.value
                if case .delete = action, project?.directory.path == entry.path {
                    project?.close()
                    project = nil
                }
                creating = false
                // `copy` is the duplicate, or the renamed folder (reopened only if it was open).
                switch action {
                case .duplicate: if let copy { open(copy) }
                case .rename: if reopen != nil, let copy { open(copy) }
                case .delete: break
                }
                await refreshLibrary()
            } catch {
                creating = false
                if let reopen { open(reopen) }
                errorMessage = (error as? PipelineError)?.message ?? error.localizedDescription
                await refreshLibrary()
            }
        }
    }
}
