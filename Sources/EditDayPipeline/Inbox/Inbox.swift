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

public struct InboxFetched: Codable, Sendable, Equatable {
    public struct File: Codable, Sendable, Equatable {
        public var name: String
        public var project: String
        public var projectDir: String
    }
    public var added: [File] = []
    /// What did not work, in words; the media is still on the server.
    public var problems: [String] = []

    public var humanLines: [String] {
        added.isEmpty && problems.isEmpty ? ["nothing new"] : added.map { "added \($0.name) to \($0.project)" } + problems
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

    public func connect(address: String, code: String) async throws(PipelineError) {
        do {
            let url = try InboxAddress.parse(address)
            let name = Host.current().localizedName ?? "Mac"
            let pairing = try await InboxClient(address: url, token: nil, session: session).pair(code: code, name: String(name.prefix(60)))
            guard pairing.role == "mac" else { throw InboxError.file("This code was made for a phone. Make one with `pair mac`.") }
            try accounts.save(InboxAccount(address: url, token: pairing.token, device: pairing.device))
        } catch { throw Self.wrap(error) }
        try? await publishProjects()
    }

    /// Forgets the token here. The server keeps the device until it is revoked there.
    public func disconnect() throws(PipelineError) {
        do { try accounts.delete() } catch { throw .user(error.message) }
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

    public func waiting() async throws(PipelineError) -> [InboxEntry] {
        let items: [InboxItem]
        do { items = try await client().waiting() } catch { throw Self.wrap(error) }
        let projects = try projects(), state = InboxState.load(folder)
        return items.map { item in
            let place: InboxEntry.Place = switch target(item, projects, state) {
            case .found(let listing): .project(title: listing.title)
            case .new(let title): .new(title: title)
            case .gone: .gone
            }
            return InboxEntry(id: item.id, name: InboxFile.safeName(item.name), kind: item.kind, size: item.size, place: place,
                              problem: state.problems[item.id])
        }
    }

    enum Target { case found(ProjectListing), new(String), gone }

    func target(_ item: InboxItem, _ projects: [ProjectListing], _ state: InboxState) -> Target {
        if let id = item.project ?? item.wanted.flatMap({ state.made[$0] }) {
            return projects.first { $0.projectId == id }.map(Target.found) ?? .gone
        }
        return item.wanted == nil ? .gone : .new(item.wantedTitle ?? "From phone")
    }
}

/// What this Mac has done with the inbox, `inbox/state.json`: so nothing is made or added twice.
struct InboxState: Codable, Equatable {
    /// The phone's id of a new project → `project.id`.
    var made: [String: String] = [:]
    /// Added to a project, but perhaps not told to the server yet.
    var added: Set<String> = []
    var problems: [String: String] = [:]

    static func load(_ folder: URL) -> InboxState {
        (try? JSONDecoder().decode(InboxState.self, from: Data(contentsOf: folder.appendingPathComponent("state.json")))) ?? InboxState()
    }

    func save(_ folder: URL) throws(PipelineError) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let file = folder.appendingPathComponent("state.json")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try encoder.encode(self).write(to: file, options: .atomic)
        } catch { throw .user("Cannot write \(file.path): \(error.localizedDescription)") }
    }
}
