import CryptoKit
import EditDayCore
import Foundation

/// Downloads a search candidate into `<project>/assets/<photo|video>/<sha8>.<ext>` with its provenance sidecar.
/// The file name comes from the content hash and the sniffed type only, never from the remote URL.
public struct AssetDownloader: Sendable {
    public static let defaultMaxBytes = 25_000_000

    private let transport: any HTTPTransport
    private let ledger: UsageLedger
    private let maxBytes: Int

    public init(ledger: UsageLedger, transport: any HTTPTransport = URLSessionTransport(), maxBytes: Int = AssetDownloader.defaultMaxBytes) {
        self.ledger = ledger; self.transport = transport; self.maxBytes = maxBytes
    }

    /// http(s), no credentials, not localhost or an IP literal.
    public static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.user() == nil, url.password() == nil,
              var host = url.host()?.lowercased(), !host.isEmpty else { return false }
        while host.hasSuffix(".") { host.removeLast() }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.contains(":") { return false }
        let last = host.split(separator: ".").last ?? ""
        return host.contains(".") && !last.allSatisfy(\.isNumber) && !last.hasPrefix("0x")
    }

    /// Returns the project-relative path of the stored asset.
    public func fetch(
        _ candidate: AssetCandidate, query: String?, projectDir: URL, project: String?, now: Date = Date()
    ) async throws(SearchError) -> String {
        guard let url = URL(string: candidate.url), Self.isAllowed(url) else { throw .badURL }
        // Downloads from a ledgered service are logged too (at $0), so no Brave/GIPHY call path bypasses the ledger.
        let service = "\(Self.safeService(candidate.service)).download"
        do { try ledger.checkBudget(service: service, estimatedUSD: 0) } catch { throw .ledger(error) }
        let response = try await load(url)
        guard (200..<300).contains(response.status) else { throw .http(service: "download", status: response.status) }
        do {
            try ledger.record(UsageEntry(
                project: project, service: service, operation: "download", units: 1, unit: "call", estCostUSD: 0))
        } catch { throw .ledger(error) }
        guard response.body.count <= maxBytes else { throw .tooLarge(maxBytes: maxBytes) }
        guard let kind = MediaSniffer.sniff(response.body) else { throw .unsupportedType }

        let hash = SHA256.hash(data: response.body).map { String(format: "%02x", $0) }.joined()
        let relative = "assets/\(kind.type.rawValue)/\(hash.prefix(8)).\(kind.ext)"
        let dest = projectDir.appendingPathComponent(relative)
        let dir = dest.deletingLastPathComponent()
        guard !Task.isCancelled else { throw .cancelled }
        // Renamed or deleted meanwhile: writing would bring the old folder back.
        guard FileManager.default.fileExists(atPath: projectDir.path) else { throw .io("the project folder is gone") }
        do {
            // A symlinked assets folder must not redirect the write (or the mkdir) outside the project.
            let root = projectDir.resolvingSymlinksInPath().path
            for existing in [dir.deletingLastPathComponent(), dir] {
                // attributesOfItem does not follow links, so a dangling link is seen too.
                guard (try? FileManager.default.attributesOfItem(atPath: existing.path)) != nil else { continue }
                guard existing.resolvingSymlinksInPath().path.hasPrefix(root + "/") else {
                    throw SearchError.io("assets folder points outside the project")
                }
            }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard dir.resolvingSymlinksInPath().path.hasPrefix(root + "/") else {
                throw SearchError.io("assets folder points outside the project")
            }
            try response.body.write(to: dest, options: .atomic)
            let source = AssetSource(
                service: candidate.service, url: Self.withoutSecrets(candidate.url),
                pageURL: candidate.pageURL.map(Self.withoutSecrets), license: candidate.license,
                attribution: candidate.attribution, query: query, fetched: now)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
            let sidecar = AssetSource.sidecarURL(for: dest)
            if Self.improves(source, on: sidecar) {
                try encoder.encode(source).write(to: sidecar, options: .atomic)
            }
        } catch let error as SearchError {
            throw error
        } catch {
            throw .io("cannot write \(relative): \(error.localizedDescription)")
        }
        return relative
    }

    /// Asks for the secure address first; the app may use no other.
    private func load(_ url: URL) async throws(SearchError) -> HTTPResponse {
        func send(_ url: URL) async throws(SearchError) -> HTTPResponse {
            var request = URLRequest(url: url)
            request.timeoutInterval = 120
            request.setValue(MeteredRequest.userAgent, forHTTPHeaderField: "User-Agent")
            return try await transport.send(request, maxBytes: maxBytes)
        }
        if let secure = Self.secured(url), secure != url {
            do {
                let response = try await send(secure)
                if (200..<300).contains(response.status), MediaSniffer.sniff(response.body) != nil { return response }
            } catch {
                switch error {
                case .offline, .cancelled, .tooLarge: throw error
                default: break
                }
            }
        }
        return try await send(url)
    }

    /// The https form of an address; nil when it names a port, which would not answer to it.
    public static func secured(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.port == nil else { return nil }
        parts.scheme = "https"
        return parts.url
    }

    /// Whether `new` says more about the same picture than the note beside it: a known license beats an unknown one.
    static func improves(_ new: AssetSource, on sidecar: URL) -> Bool {
        func known(_ source: AssetSource) -> Bool { source.license.map { !$0.isEmpty && !$0.hasPrefix("unknown") } ?? false }
        guard let data = try? Data(contentsOf: sidecar) else { return true }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let old = try? decoder.decode(AssetSource.self, from: data) else { return true }
        return !known(old) && (known(new) || old.service == "local")
    }

    static func safeService(_ service: String) -> String {
        ["brave", "openverse", "wikipedia", "giphy"].contains(service) ? service : "other"
    }

    static func withoutSecrets(_ text: String) -> String {
        guard var c = URLComponents(string: text) else { return text }
        c.user = nil; c.password = nil
        if let items = c.queryItems {
            let kept = items.filter { !["api_key", "apikey", "key", "token", "access_token"].contains($0.name.lowercased()) }
            c.queryItems = kept.isEmpty ? nil : kept
        }
        return c.string ?? text
    }
}
