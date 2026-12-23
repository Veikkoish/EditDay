import EditDayCore
import EditDayServices
import Foundation

/// `derived/candidates.json`: the last `eday assets search`, which `eday assets fetch <n>` picks from.
public struct AssetCandidatesFile: Codable, Sendable, Equatable {
    public var query: String
    public var source: String
    public var candidates: [AssetCandidate]
}

public struct AssetSearchSummary: Codable, Sendable, Equatable {
    public var source: String
    public var query: String
    public var candidates: [AssetCandidate]

    public var humanLines: [String] {
        if candidates.isEmpty { return ["\(source): no results"] }
        var lines = candidates.prefix(28).enumerated().map { i, c in
            let size = if let w = c.width, let h = c.height { "  \(w)×\(h)" } else { "" }
            return "\(i + 1). \(c.title.prefix(60))\(size)  \((c.license ?? "license unknown").prefix(40))"
        }
        lines.append("download one with: eday assets fetch <n>")
        return lines
    }
}

public struct AssetFetchSummary: Codable, Sendable, Equatable {
    public var asset: String
    public var service: String
    public var license: String?
    public var attribution: String?

    public var humanLines: [String] {
        var lines = ["saved \(asset) (\(service), \(license ?? "license unknown"))"]
        if let attribution { lines.append("attribution: \(attribution.prefix(200))") }
        lines.append("check the license before publishing")
        return lines
    }
}

/// `eday assets search | fetch`.
public struct AssetSearch: Sendable {
    static let file = "derived/candidates.json"
    static let pendingSources = ["pixabay", "pexels"]

    private let paths: EditDayPaths
    private let secrets: Secrets
    private let transport: any HTTPTransport

    public init(paths: EditDayPaths = EditDayPaths()) {
        self.init(paths: paths, secrets: Secrets(paths: paths), transport: URLSessionTransport())
    }

    init(paths: EditDayPaths, secrets: Secrets, transport: any HTTPTransport) {
        self.paths = paths; self.secrets = secrets; self.transport = transport
    }

    public func search(_ query: String, source: String, limit: Int, projectDir: URL) async throws(PipelineError) -> AssetSearchSummary {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw .user("search query is empty") }
        guard (1...20).contains(limit) else { throw .user("--limit must be between 1 and 20") }
        if Self.pendingSources.contains(source) { throw .user("\(source): key pending; use brave, openverse, wikipedia or giphy") }
        let found: [AssetCandidate]
        do throws(Failure) { found = try await find(query, source: source, limit: limit, projectDir: projectDir) } catch { throw error.pipeline }
        let saved = AssetCandidatesFile(query: query, source: source, candidates: found)
        try TranscriptFiles.write(saved, to: projectDir.appendingPathComponent(Self.file))
        return AssetSearchSummary(source: source, query: query, candidates: found)
    }

    /// Why a search or download failed: at the service, or before it was asked.
    enum Failure: Error {
        case search(SearchError), other(PipelineError)

        var pipeline: PipelineError {
            switch self {
            case .search(let error): AssetSearch.map(error)
            case .other(let error): error
            }
        }
    }

    /// Searches without noting the results anywhere: `derived/candidates.json` belongs to `eday assets`.
    func find(_ query: String, source: String, limit: Int, projectDir: URL) async throws(Failure) -> [AssetCandidate] {
        let ledger: UsageLedger, project: String
        do throws(PipelineError) { (ledger, project) = (try self.ledger(), try Self.project(projectDir).id) } catch { throw .other(error) }
        let client: any MediaSearchClient
        switch source {
        case "brave": client = BraveSearchClient(secrets: secrets, ledger: ledger, project: project, transport: transport)
        case "giphy": client = GiphySearchClient(secrets: secrets, ledger: ledger, project: project, transport: transport)
        case "openverse": client = OpenverseSearchClient(ledger: ledger, project: project, transport: transport)
        case "wikipedia": client = WikipediaSearchClient(ledger: ledger, project: project, transport: transport)
        default: throw .other(.user("unknown source '\(source)' (brave, openverse, wikipedia or giphy)"))
        }
        do { return try await client.search(query, limit: limit) } catch { throw .search(error) }
    }

    /// Downloads one result into the project with its source note. Returns its path in the project.
    func download(_ candidate: AssetCandidate, query: String, projectDir: URL) async throws(Failure) -> String {
        let ledger: UsageLedger, project: String
        do throws(PipelineError) { (ledger, project) = (try self.ledger(), try Self.project(projectDir).id) } catch { throw .other(error) }
        do {
            return try await AssetDownloader(ledger: ledger, transport: transport)
                .fetch(candidate, query: query, projectDir: projectDir, project: project)
        } catch { throw .search(error) }
    }

    /// The small picture a service shows for a result; nil when there is none or it cannot be loaded.
    func thumbnail(_ candidate: AssetCandidate) async -> Data? {
        guard let url = candidate.thumbURL.flatMap(URL.init(string:)).flatMap({ AssetDownloader.secured($0) ?? $0 }), AssetDownloader.isAllowed(url) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("EditDay/1.0", forHTTPHeaderField: "User-Agent")
        guard let response = try? await transport.send(request, maxBytes: 3_000_000), response.status == 200 else { return nil }
        return response.body
    }

    /// `n` is 1-based, as printed by `search`.
    public func fetch(_ n: Int, projectDir: URL) async throws(PipelineError) -> AssetFetchSummary {
        let url = projectDir.appendingPathComponent(Self.file)
        guard FileManager.default.fileExists(atPath: url.path) else { throw .user("no search results; run eday assets search first") }
        let saved = try TranscriptFiles.read(AssetCandidatesFile.self, url)
        guard n >= 1, n <= saved.candidates.count else {
            throw .user(saved.candidates.isEmpty ? "the last search found nothing" : "pick a result from 1 to \(saved.candidates.count)")
        }
        let candidate = saved.candidates[n - 1]
        let asset: String
        do throws(Failure) { asset = try await download(candidate, query: saved.query, projectDir: projectDir) } catch { throw error.pipeline }
        return AssetFetchSummary(asset: asset, service: candidate.service, license: candidate.license, attribution: candidate.attribution)
    }

    private func ledger() throws(PipelineError) -> UsageLedger {
        let config = try wrapStore { () throws(StoreError) in try Config.load(paths: paths) }
        do { return UsageLedger(paths: paths, config: config, pricing: try Pricing.bundled()) } catch {
            throw .user("cannot load pricing.json: \(error)")
        }
    }

    private static func project(_ dir: URL) throws(PipelineError) -> Project {
        try wrapStore { () throws(StoreError) in try ProjectStore(directory: dir).load() }
    }

    static func map(_ error: SearchError) -> PipelineError {
        if case .ledger(let e) = error { return .usage(e) }
        return .user(error.message)
    }
}
