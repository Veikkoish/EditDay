import CoreGraphics
import EditDayCore
import EditDayServices
import Foundation
import ImageIO
import Observation

/// The app's picture search: one query at a time, small previews, and downloads that keep where a picture came from.
/// It asks a service only when told to; typing sends nothing.
@MainActor @Observable
public final class ImageSearch {
    public enum Source: String, CaseIterable, Identifiable, Sendable {
        case openverse, brave
        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }
        /// What to know before searching there.
        public var note: String {
            switch self {
            case .openverse: "Free pictures with a stated license."
            case .brave: "The whole web. Each search is paid, and licenses are unknown."
            }
        }
    }

    public enum Phase: Equatable, Sendable {
        case idle, searching, found
        case nothing(query: String)
        case failed(String)
    }

    public static let limit = 20

    public var query = ""
    public var source = Source.openverse
    public private(set) var phase = Phase.idle
    public private(set) var results: [AssetCandidate] = []
    public private(set) var thumbnails: [String: CGImage] = [:]
    /// The result whose details are shown.
    public var selected: String?
    /// The result being downloaded.
    public private(set) var downloading: String?

    /// The words of the last search, which `results` were found with.
    @ObservationIgnored private var asked = ""
    @ObservationIgnored private var askedSource = Source.openverse
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let projectDir: URL
    /// Made anew for each search, so that a key added meanwhile is seen.
    @ObservationIgnored private let service: @Sendable () -> AssetSearch

    public init(projectDir: URL, paths: EditDayPaths) {
        self.projectDir = projectDir
        service = { AssetSearch(paths: paths) }
    }

    init(projectDir: URL, service: @escaping @Sendable () -> AssetSearch) {
        self.projectDir = projectDir
        self.service = service
    }

    /// Fixed results without a service, for snapshots.
    public init(projectDir: URL, still phase: Phase, results: [AssetCandidate] = [], thumbnails: [String: CGImage] = [:]) {
        self.projectDir = projectDir
        service = { AssetSearch() }
        self.phase = phase
        self.results = results
        self.thumbnails = thumbnails
    }

    public var selectedResult: AssetCandidate? { results.first { $0.id == selected } }

    /// Replaces any search under way.
    public func search() {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Asked once: a double click must not pay twice.
        guard !query.isEmpty, phase != .searching || (query, source) != (asked, askedSource) else { return }
        task?.cancel()
        (asked, askedSource) = (query, source)
        phase = .searching
        (results, thumbnails, selected) = ([], [:], nil)
        let source = source, dir = projectDir, make = service
        task = Task { [weak self] in
            let service = await Task.detached { make() }.value
            do throws(AssetSearch.Failure) {
                let found = try await service.find(query, source: source.rawValue, limit: Self.limit, projectDir: dir)
                guard let self, !Task.isCancelled else { return }
                self.show(found)
                await self.loadThumbnails(service)
            } catch {
                guard let self, !Task.isCancelled else { return }
                if case .search(.cancelled) = error { self.phase = .idle } else { self.phase = .failed(Self.explain(error, source: source)) }
            }
        }
    }

    /// False once its project was closed: nothing may be placed or reported any more.
    @ObservationIgnored public private(set) var isOpen = true

    public func close() {
        isOpen = false
        cancel()
        downloadTask?.cancel()
    }

    /// Stops a search or its previews; what was found stays.
    public func cancel() {
        task?.cancel()
        if phase == .searching { phase = .idle }
    }

    /// Downloads a result into the project, beside a note of its source, license and author, then hands it over.
    /// Says nothing after `stopDownload` or `close`.
    public func download(_ candidate: AssetCandidate, done: @escaping @MainActor (Result<URL, PipelineError>) async -> Void) {
        guard downloading == nil, isOpen else { return }
        downloading = candidate.id
        let make = service, dir = projectDir, query = asked, fallback = source
        downloadTask = Task { [weak self] in
            let service = await Task.detached { make() }.value
            let result: Result<URL, PipelineError>
            do throws(AssetSearch.Failure) {
                result = .success(dir.appendingPathComponent(try await service.download(candidate, query: query, projectDir: dir)))
            } catch {
                result = .failure(.user(Self.explain(error, source: Source(rawValue: candidate.service) ?? fallback, downloading: true)))
            }
            guard let self else { return }
            if !Task.isCancelled { await done(result) }
            self.downloading = nil
        }
    }

    /// Ends a download and waits until nothing more is written: for before the project folder is moved or deleted.
    public func stopDownload() async {
        downloadTask?.cancel()
        await downloadTask?.value
    }

    private func show(_ found: [AssetCandidate]) {
        var seen = Set<String>()
        results = found.filter { $0.mediaType == .photo && seen.insert($0.id).inserted }
        phase = results.isEmpty ? .nothing(query: asked) : .found
    }

    /// A few at a time: services limit how fast they are asked.
    private func loadThumbnails(_ service: AssetSearch) async {
        await withTaskGroup(of: (String, CGImage?).self) { group in
            var waiting = results[...]
            func next() {
                guard !Task.isCancelled, let candidate = waiting.popFirst() else { return }
                group.addTask { (candidate.id, await service.thumbnail(candidate).flatMap(Self.decode)) }
            }
            for _ in 0..<4 { next() }
            for await (id, image) in group {
                if let image, !Task.isCancelled { thumbnails[id] = image }
                next()
            }
        }
    }

    nonisolated static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 400,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// What happened and what to do about it, for someone who never saw the command line.
    nonisolated static func explain(_ failure: AssetSearch.Failure, source: Source, downloading: Bool = false) -> String {
        guard case .search(let error) = failure else { return failure.pipeline.message }
        switch error {
        case .offline: return "You are offline. Connect to the internet and try again."
        case .timedOut: return "\(downloading ? "The download" : source.title) took too long. Try again."
        case .cancelled: return "Cancelled."
        case .insecure: return "This site has no secure download. Pick another."
        case .missingKey(let name): return "\(source.title) needs a key: \(name) in EditDay's .env file."
        case .rateLimited(_, let minutes): return "\(source.title) allows no more searches for now. Try again in \(minutes) min."
        case .http(_, let status):
            return downloading ? "The picture cannot be downloaded (HTTP \(status)). Pick another." : "\(source.title) is not working right now (HTTP \(status)). Try again later."
        case .transport: return downloading ? "The picture cannot be downloaded. Pick another." : "\(source.title) cannot be reached. Try again later."
        case .decode: return "\(source.title) sent an answer that EditDay cannot read."
        case .tooLarge(let bytes): return "The picture is larger than \(bytes / 1_000_000) MB. Pick another."
        case .unsupportedType, .badURL: return "This is not a picture EditDay can use. Pick another."
        case .io(let message): return message
        case .ledger: return failure.pipeline.message
        }
    }
}

extension AssetCandidate {
    /// For a tile: the license alone.
    public var shortLicense: String { license.flatMap { $0.hasPrefix("unknown") ? nil : $0 } ?? "License unknown" }

    /// Service, license and whom to credit. An unknown license says what to do about it.
    public var licenseLine: String {
        let known = license.map { !$0.isEmpty && !$0.hasPrefix("unknown") } ?? false
        let author = attribution?.components(separatedBy: " is licensed ").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return service.capitalized + " · " + (known ? shortLicense : "License unknown, check it before you publish") + (author.isEmpty ? "" : " · " + author)
    }

    /// Only a web address may be opened; the text comes from a search service.
    public var page: URL? {
        guard let url = pageURL.flatMap(URL.init(string:)), ["https", "http"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }
}
