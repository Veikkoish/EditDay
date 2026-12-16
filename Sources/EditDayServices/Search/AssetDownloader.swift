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
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        request.setValue(MeteredRequest.userAgent, forHTTPHeaderField: "User-Agent")
        let response = try await transport.send(request, maxBytes: maxBytes)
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
            if !FileManager.default.fileExists(atPath: sidecar.path) {
                try encoder.encode(source).write(to: sidecar, options: .atomic)
            }
        } catch let error as SearchError {
            throw error
        } catch {
            throw .io("cannot write \(relative): \(error.localizedDescription)")
        }
        return relative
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
