import EditDayCore
import EditDayInboxKit
import EditDayMedia
import EditDayServices
import Foundation

extension Inbox {
    /// Downloads media into its projects, one file after the other. `only`: these items (default: all that wait).
    /// `into`: this project instead of the one chosen on the phone.
    /// One file that fails does not stop the others; a server that is gone does.
    /// `again` false leaves out what did not work before, for looking every minute without downloading the same file for ever.
    /// `downloads` false only makes the projects that were asked for on the phone.
    public func fetch(only: Set<String>? = nil, into: URL? = nil, again: Bool = true, downloads: Bool = true,
                      progress: (@Sendable (_ name: String, _ done: Double) -> Void)? = nil) async throws(PipelineError) -> InboxFetched {
        let client = try client()
        let lock: FileLock
        do { lock = try await FileLock.acquire(at: folder.appendingPathComponent("lock"), timeout: .seconds(1)) } catch {
            throw error == .inFlight ? .user("Media from the phone is being fetched already.") : .user(error.message)
        }
        defer { withExtendedLifetime(lock) {} }
        var state = InboxState.load(folder), out = InboxFetched()
        if only == nil { try await makeProjects(&state, &out, client: client) }
        guard downloads else { return out }
        let items: [InboxItem]
        do {
            let known = state.problems
            items = try await client.waiting().items.filter { only?.contains($0.id) ?? (again || known[$0.id] == nil) }
        } catch { throw Self.wrap(error) }
        if let only, let missing = only.first(where: { id in !items.contains { $0.id == id } }) { throw .user("nothing with the id \(missing) is waiting") }

        for item in items {
            let name = InboxFile.safeName(item.name)
            do {
                if !state.added.contains(item.id) {
                    let project = try await place(item, into: into, state: &state, client: client)
                    let file = folder.appendingPathComponent(item.id, isDirectory: true).appendingPathComponent(name)
                    guard InboxFile.kind(ofName: name) == item.kind else { throw InboxError.file("EditDay does not take this kind of file.") }
                    try await InboxDownload.run(item, client: client, to: file) { progress?(name, $0) }
                    try await add(file, item, to: project, state: &state)
                    state.added.insert(item.id); state.problems[item.id] = nil
                    try state.save(folder)
                    try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                    out.added.append(.init(name: name, project: project.title, projectDir: project.path))
                }
                try await client.taken(item.id)
                state.added.remove(item.id)
                try state.save(folder)
            } catch {
                let stops = Task.isCancelled || [.unreachable, .notPaired, .cancelled].contains(error as? InboxError)
                if stops {
                    if out.added.isEmpty, out.made.isEmpty { throw Self.wrap(error) }
                    out.problems.append(Self.wrap(error).message)
                    return out
                }
                state.problems[item.id] = Self.wrap(error).message
                try state.save(folder)
                out.problems.append("\(name): \(Self.wrap(error).message)")
            }
        }
        if let left = try? await client.waiting() { InboxNote.save(left, state, folder) }
        return out
    }

    /// Projects asked for on the phone show up at once, also while their footage is still on its way.
    private func makeProjects(_ state: inout InboxState, _ out: inout InboxFetched, client: InboxClient) async throws(PipelineError) {
        let wanted: [InboxProject]
        do { wanted = try await client.projects().wanted } catch { throw Self.wrap(error) }
        for project in wanted {
            do {
                if let made = state.made[project.id] {
                    try await client.made(wanted: project.id, project: made)
                } else {
                    out.made.append(try await make(project, state: &state, client: client).title)
                }
            } catch { out.problems.append("\(project.title): \(Self.wrap(error).message)") }
        }
        if !out.made.isEmpty { try? await publishProjects() }
    }

    private func make(_ wanted: InboxProject, state: inout InboxState, client: InboxClient) async throws -> ProjectListing {
        let root = try ImportFiles.projectsRoot(projectsDir, paths: paths)
        // From a crash between making the project and noting it.
        if let title = state.making?[wanted.id], let left = try projects().first(where: { $0.title == title && Self.isEmpty($0) }) {
            return try await note(left, wanted, &state, client)
        }
        let plain = InboxFile.safeName(wanted.title.replacingOccurrences(of: "/", with: "-"))
        guard let free = ProjectFolder.freeTitle(plain, in: root) else { throw InboxError.file("A project cannot be called “\(wanted.title)”.") }
        state.making = (state.making ?? [:]).merging([wanted.id: free]) { $1 }
        try state.save(folder)
        // The user may be working in another project; a new one from the phone does not take its place.
        let active = try? ActiveProject.load(paths: paths)
        let made = try NewProject(paths: paths).run(name: free, projectsDir: root)
        if let active { try active.save(paths: paths) }
        guard let found = try projects().first(where: { $0.projectId == made.id }) else { throw InboxError.file("The new project could not be opened.") }
        return try await note(found, wanted, &state, client)
    }

    private func note(_ project: ProjectListing, _ wanted: InboxProject, _ state: inout InboxState, _ client: InboxClient) async throws -> ProjectListing {
        state.made[wanted.id] = project.projectId
        state.making?[wanted.id] = nil
        state.clips = (state.clips ?? [:]).merging([project.projectId: []]) { old, _ in old }
        try state.save(folder)
        try await client.made(wanted: wanted.id, project: project.projectId)
        return project
    }

    private static func isEmpty(_ project: ProjectListing) -> Bool {
        guard let found = try? ProjectStore(directory: URL(fileURLWithPath: project.path)).load() else { return false }
        return found.sources.isEmpty && found.cuts.isEmpty && found.cutaways.isEmpty
    }

    private func place(_ item: InboxItem, into: URL?, state: inout InboxState, client: InboxClient) async throws -> ProjectListing {
        if let into {
            let id = try ProjectStore(directory: into).load().id
            guard let found = try projects().first(where: { $0.projectId == id }) else { throw PipelineError.user("not a project of this Mac: \(into.path)") }
            return found
        }
        switch target(item, try projects(), state) {
        case .gone: throw InboxError.file("Its project is not on this Mac any more. Choose another one.")
        case .found(let listing):
            if item.project == nil, let wanted = item.wanted { try await client.made(wanted: wanted, project: listing.projectId) }
            return listing
        case .new(let title):
            guard let wanted = item.wanted else { throw InboxError.badAnswer }
            return try await make(InboxProject(id: wanted, title: title), state: &state, client: client)
        }
    }

    /// Videos become footage; photos and sound go to `assets/inbox`. Never twice. In a project made for the phone the videos also go on the
    /// timeline, in the order of the phone, until somebody has begun to edit.
    private func add(_ file: URL, _ item: InboxItem, to project: ProjectListing, state: inout InboxState) async throws {
        let directory = URL(fileURLWithPath: project.path, isDirectory: true)
        if item.kind != .video, Self.holds(item, directory.appendingPathComponent("assets/inbox")) { return }
        let summary = try await ImportFiles(paths: paths).run(files: [file], projectDir: directory, copy: true)
        if !summary.skipped.isEmpty { throw InboxError.file("EditDay does not take this kind of file.") }
        guard item.kind == .video, var clips = state.clips?[project.projectId] else { return }
        let new = InboxState.Clip(mediaId: "sha256:" + item.sha256, place: item.place ?? 0)
        guard !clips.contains(where: { $0.mediaId == new.mediaId }) else { return }
        let before = clips
        let store = ProjectStore(directory: directory)
        var trial = try store.load()
        if try InboxTimeline.place(new, among: before, in: &trial) {
            _ = try store.mutate(command: "inbox") { edited in
                _ = try InboxTimeline.place(new, among: before, in: &edited)
                return "put \(file.lastPathComponent) from the phone on the timeline"
            }
        }
        clips.append(new)
        state.clips?[project.projectId] = clips
    }

    private static func holds(_ item: InboxItem, _ folder: URL) -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.contains { InboxFile.size($0) == item.size && (try? InboxFile.sha256($0)) == item.sha256 }
    }
}
