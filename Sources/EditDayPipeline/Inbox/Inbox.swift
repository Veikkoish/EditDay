import EditDayCore
import EditDayInboxKit
import EditDayServices
import Foundation

/// The Mac's place on the server, `secrets/inbox.json` (0600).
struct InboxAccount: Codable, Sendable, Equatable {
    var address: URL
    var token: String
    var device: String
}

/// Media that waits on the server, and where it goes.
public struct InboxEntry: Codable, Sendable, Equatable, Identifiable, CustomStringConvertible {
    public enum Place: Codable, Sendable, Equatable {
        case project(title: String)
        /// Made when the media is fetched.
        case new(title: String)
        /// The project is not on this Mac any more.
        case gone
    }
    public var id: String
    public var name: String
    public var kind: InboxKind
    public var size: Int
    public var place: Place
    /// Why an earlier try did not work.
    public var problem: String?

    public init(id: String, name: String, kind: InboxKind, size: Int, place: Place, problem: String? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.size = size; self.place = place; self.problem = problem
    }

    /// One line for the terminal.
    public var description: String {
        let to = switch place {
        case .project(let title): "→ \(title)"
        case .new(let title): "→ new project \(title)"
        case .gone: "→ its project is gone (choose one: eday inbox fetch \(id) --project <dir>)"
        }
        return "\(id)  \(name)  \(size.formatted(.byteCount(style: .file)))  \(to)" + (problem.map { "  (\($0))" } ?? "")
    }
}

/// Files the phone has not sent whole yet.
public struct InboxComing: Codable, Sendable, Equatable, Identifiable {
    /// `project.id`; nil while the project is not made.
    public var project: String?
    public var title: String
    public var files: Int
    public var size: Int
    public var id: String { project ?? title }
    public init(project: String? = nil, title: String, files: Int, size: Int) { self.project = project; self.title = title; self.files = files; self.size = size }

    public var words: String { "\(files) \(files == 1 ? "file" : "files") (\(size.formatted(.byteCount(style: .file)))) still on the way from the phone" }
}

public struct InboxOverview: Codable, Sendable, Equatable {
    public var entries: [InboxEntry]
    public var coming: [InboxComing]

    public var humanLines: [String] {
        entries.isEmpty && coming.isEmpty ? ["nothing new"] : entries.map(\.description) + coming.map { "\($0.title): \($0.words)" }
    }
}

public struct InboxFetched: Codable, Sendable, Equatable {
    public struct File: Codable, Sendable, Equatable {
        public var name: String
        public var project: String
        public var projectDir: String
    }
    public var added: [File] = []
    /// Titles of projects asked for on the phone and made now.
    public var made: [String] = []
    /// What did not work, in words; the media is still on the server.
    public var problems: [String] = []

    public var humanLines: [String] {
        added.isEmpty && problems.isEmpty && made.isEmpty ? ["nothing new"] : made.map { "made the project \($0)" } + added.map { "added \($0.name) to \($0.project)" } + problems
    }
}

/// Photos and videos sent from the phone, through the server at home (ADR 0037). EditDay works the same without it.
public struct Inbox: Sendable {
    public var paths: EditDayPaths
    let session: URLSession
    let projectsDir: URL?

    public init(paths: EditDayPaths) { self.init(paths: paths, projectsDir: nil) }
    init(paths: EditDayPaths, projectsDir: URL?, session: URLSession = InboxClient.session()) {
        self.paths = paths; self.projectsDir = projectsDir; self.session = session
    }

    private var accounts: SecretFileStore<InboxAccount> { .init(file: paths.secretsDir.appendingPathComponent("inbox.json")) }
    var folder: URL { paths.home.appendingPathComponent("inbox", isDirectory: true) }

    // MARK: - The connection

    public var isConnected: Bool { accounts.load() != nil }
    /// Only the name of the machine.
    public var host: String? { accounts.load()?.address.host() }

    /// The machine an address or a pasted line leads to; to be shown and agreed to first, because it may come from anybody. Nil when it is neither.
    public static func host(in text: String) -> String? { (InboxInvitation(text)?.address ?? (try? InboxAddress.parse(text)))?.host() }
    /// Whether the code is in the line already.
    public static func hasCode(_ text: String) -> Bool { InboxInvitation(text) != nil }

    /// `address`: the server's, or the whole line that `pair mac` shows; then `code` is in it.
    public func connect(address: String, code: String) async throws(PipelineError) {
        do {
            let invitation = InboxInvitation(address)
            guard invitation?.role != "phone" else { throw InboxError.file("This code was made for a phone. Make one with `pair mac`.") }
            let url = try invitation?.address ?? InboxAddress.parse(address), code = invitation?.code ?? code
            let name = Host.current().localizedName ?? "Mac"
            let pairing = try await InboxClient(address: url, token: nil, session: session).pair(code: code, name: String(name.prefix(60)))
            guard pairing.role == "mac" else { throw InboxError.file("This code was made for a phone. Make one with `pair mac`.") }
            try accounts.save(InboxAccount(address: url, token: pairing.token, device: pairing.device))
        } catch { throw Self.wrap(error) }
        try? await publishProjects()
    }

    /// Forgets the token here and ends it on the server. False when the server could not be told, so it still lets the token in.
    @discardableResult
    public func disconnect() async throws(PipelineError) -> Bool {
        var told = true
        if let client = try? client() {
            do { try await client.leave() } catch { told = error == .notPaired }
        }
        do { try accounts.delete() } catch { throw .user(error.message) }
        return told
    }

    /// The devices the server lets in.
    public func devices() async throws(PipelineError) -> [InboxDevice] {
        do { return try await client().devices() } catch { throw Self.wrap(error) }
    }

    /// Shuts a device out at once.
    public func revoke(_ device: String) async throws(PipelineError) {
        do { try await client().revoke(device) } catch { throw Self.wrap(error) }
    }

    public func status() async throws(PipelineError) -> InboxStatus {
        do { return try await client().status() } catch { throw Self.wrap(error) }
    }

    func client() throws(PipelineError) -> InboxClient {
        guard let account = accounts.load() else { throw .user("No server is connected. Connect one with eday inbox connect <address>.") }
        return InboxClient(address: account.address, token: account.token, session: session)
    }

    static func wrap(_ error: any Error) -> PipelineError {
        switch error {
        case let error as PipelineError: error
        case let error as InboxError: .user(error.message)
        case let error as SocialError: .user(error.message)
        default: .user(error.localizedDescription)
        }
    }

    // MARK: - What is there

    /// The names the phone can choose from.
    public func publishProjects() async throws(PipelineError) {
        let client = try client()
        let listed = try projects().map { InboxProject(id: $0.projectId, title: String($0.title.prefix(120))) }
        do { try await client.publish(Array(listed.prefix(1000))) } catch { throw Self.wrap(error) }
    }

    func projects() throws(PipelineError) -> [ProjectListing] {
        try ProjectLibrary.list(paths: paths, projectsDir: projectsDir).filter { $0.unavailable != true && !$0.projectId.isEmpty }
            .sorted { $0.modified > $1.modified }
    }

    public func waiting() async throws(PipelineError) -> [InboxEntry] { try await overview().entries }

    /// What can be fetched and what is still on its way to the server.
    public func overview() async throws(PipelineError) -> InboxOverview {
        let waiting: InboxWaiting, asked: [InboxProject]
        do {
            let client = try client()
            waiting = try await client.waiting()
            asked = waiting.coming.isEmpty ? [] : try await client.projects().wanted
        } catch { throw Self.wrap(error) }
        let projects = try projects(), state = InboxState.load(folder)
        InboxNote.save(waiting, state, folder)
        let coming = waiting.coming.map { coming in
            let id = coming.project ?? coming.wanted.flatMap { state.made[$0] }
            let title = projects.first { $0.projectId == id }?.title ?? asked.first { $0.id == coming.wanted }?.title
            return InboxComing(project: id, title: title ?? "A project that is not on this Mac", files: coming.files, size: coming.size)
        }
        let entries = waiting.items.map { item in
            let place: InboxEntry.Place = switch target(item, projects, state) {
            case .found(let listing): .project(title: listing.title)
            case .new(let title): .new(title: title)
            case .gone: .gone
            }
            return InboxEntry(id: item.id, name: InboxFile.safeName(item.name), kind: item.kind, size: item.size, place: place,
                              problem: state.problems[item.id])
        }
        return InboxOverview(entries: entries, coming: coming)
    }

    enum Target { case found(ProjectListing), new(String), gone }

    func target(_ item: InboxItem, _ projects: [ProjectListing], _ state: InboxState) -> Target {
        if let id = item.project ?? item.wanted.flatMap({ state.made[$0] }) {
            return projects.first { $0.projectId == id }.map(Target.found) ?? .gone
        }
        return item.wanted == nil ? .gone : .new(item.wantedTitle ?? "From phone")
    }
}

extension InboxDevice {
    /// One line for the terminal.
    public var line: String {
        let last = seen.map { Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .shortened) } ?? "never"
        return "\(id)  \(role)  \(name)  last seen \(last)\(you ? "  (this Mac)" : "")"
    }
}
