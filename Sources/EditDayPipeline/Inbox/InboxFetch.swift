import EditDayCore
import EditDayInboxKit
import EditDayMedia
import EditDayServices
import Foundation

extension Inbox {
    /// Downloads media into its projects, one file after the other. `only`: these items (default: all that wait).
    /// `into`: this project instead of the one chosen on the phone.
    /// One file that fails does not stop the others; a server that is gone does.
    public func fetch(only: Set<String>? = nil, into: URL? = nil,
                      progress: (@Sendable (_ name: String, _ done: Double) -> Void)? = nil) async throws(PipelineError) -> InboxFetched {
        let client = try client()
        let lock: FileLock
        do { lock = try await FileLock.acquire(at: folder.appendingPathComponent("lock"), timeout: .seconds(1)) } catch {
            throw error == .inFlight ? .user("Media from the phone is being fetched already.") : .user(error.message)
        }
        defer { withExtendedLifetime(lock) {} }
        let items: [InboxItem]
        do { items = try await client.waiting().filter { only?.contains($0.id) ?? true } } catch { throw Self.wrap(error) }
        if let only, let missing = only.first(where: { id in !items.contains { $0.id == id } }) { throw .user("nothing with the id \(missing) is waiting") }

        var state = InboxState.load(folder), out = InboxFetched()
        for item in items {
            let name = InboxFile.safeName(item.name)
            do {
                if !state.added.contains(item.id) {
                    let project = try await place(item, into: into, state: &state, client: client)
                    let file = folder.appendingPathComponent(item.id, isDirectory: true).appendingPathComponent(name)
                    guard InboxFile.kind(ofName: name) == item.kind else { throw InboxError.file("EditDay does not take this kind of file.") }
                    try await InboxDownload.run(item, client: client, to: file) { progress?(name, $0) }
                    try await add(file, item, to: project)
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
                    if out.added.isEmpty { throw Self.wrap(error) }
                    out.problems.append(Self.wrap(error).message)
                    return out
                }
                state.problems[item.id] = Self.wrap(error).message
                try state.save(folder)
                out.problems.append("\(name): \(Self.wrap(error).message)")
            }
        }
        return out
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
            let root = try ImportFiles.projectsRoot(projectsDir, paths: paths)
            let plain = InboxFile.safeName(title.replacingOccurrences(of: "/", with: "-"))
            guard let free = ProjectFolder.freeTitle(plain, in: root) else { throw InboxError.file("A project cannot be called “\(title)”.") }
            // The user may be working in another project; a new one from the phone does not take its place.
            let active = try? ActiveProject.load(paths: paths)
            let made = try NewProject(paths: paths).run(name: free, projectsDir: root)
            if let active { try active.save(paths: paths) }
            state.made[wanted] = made.id
            try state.save(folder)
            try await client.made(wanted: wanted, project: made.id)
            guard let found = try projects().first(where: { $0.projectId == made.id }) else { throw InboxError.file("The new project could not be opened.") }
            return found
        }
    }

    /// Videos become footage, off the timeline; photos and sound go to `assets/inbox`. Never twice.
    private func add(_ file: URL, _ item: InboxItem, to project: ProjectListing) async throws {
        let directory = URL(fileURLWithPath: project.path, isDirectory: true)
        if item.kind != .video, Self.holds(item, directory.appendingPathComponent("assets/inbox")) { return }
        let summary = try await ImportFiles(paths: paths).run(files: [file], projectDir: directory, copy: true)
        if !summary.skipped.isEmpty { throw InboxError.file("EditDay does not take this kind of file.") }
    }

    private static func holds(_ item: InboxItem, _ folder: URL) -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.contains { InboxFile.size($0) == item.size && (try? InboxFile.sha256($0)) == item.sha256 }
    }
}
