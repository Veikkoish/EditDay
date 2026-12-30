import Foundation

/// A sound effect found on the web. All of them are CC0: free for any use, no credit asked.
public struct SoundCandidate: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var service: String
    public var title: String
    public var seconds: Double
    /// Where a person can read about it and its license.
    public var pageURL: String?
    public var license: String
    /// The file, where the service gives a lasting address. Otherwise it is asked for when needed.
    public var url: String?

    public init(id: String, service: String, title: String, seconds: Double, pageURL: String? = nil, license: String, url: String? = nil) {
        self.id = id; self.service = service; self.title = title; self.seconds = seconds
        self.pageURL = pageURL; self.license = license; self.url = url
    }
}

public protocol SoundSearchClient: Sendable {
    func search(_ query: String, limit: Int) async throws(SearchError) -> [SoundCandidate]
    /// Where the sound can be loaded from now.
    func file(of sound: SoundCandidate) async throws(SearchError) -> URL
}

/// Lots of Sounds: the part of its catalog that needs no key, at most 12 sounds for a search (ADR 0065).
public struct LotsOfSoundsClient: SoundSearchClient {
    public static let service = "lotsofsounds"
    static let endpoint = "https://api.lotsofsounds.com/api/v1/sounds/sample"
    private let ledger: UsageLedger, project: String?, transport: any HTTPTransport

    public init(ledger: UsageLedger, project: String?, transport: any HTTPTransport = URLSessionTransport()) {
        self.ledger = ledger; self.project = project; self.transport = transport
    }

    private func request(_ operation: String) -> MeteredRequest {
        MeteredRequest(transport: transport, ledger: ledger, project: project, service: "\(Self.service).\(operation)", unit: "call", name: "Lots of Sounds")
    }

    /// Ids go into addresses and file names.
    static func isSafe(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    public func search(_ query: String, limit: Int) async throws(SearchError) -> [SoundCandidate] {
        let request = request("search")
        let data = try await request.get(Self.endpoint, query: [("q", query), ("limit", String(min(max(1, limit), 12)))])
        return try request.decode(Found.self, from: data).data.compactMap { sound in
            guard Self.isSafe(sound.id) else { return nil }
            // Its sounds come from Freesound and keep their number there.
            let number = sound.id.hasPrefix("fs-") ? sound.id.dropFirst(3) : ""
            let page = !number.isEmpty && number.allSatisfy(\.isNumber) ? "https://freesound.org/s/\(number)/" : nil
            return SoundCandidate(id: sound.id, service: Self.service, title: sound.name ?? sound.id, seconds: sound.duration ?? 0, pageURL: page, license: "CC0 1.0")
        }
    }

    public func file(of sound: SoundCandidate) async throws(SearchError) -> URL {
        guard Self.isSafe(sound.id) else { throw .badURL }
        let request = request("download")
        let data = try await request.get("\(Self.endpoint)/\(sound.id)/stream", query: [])
        guard let url = URL(string: try request.decode(Stream.self, from: data).data.stream_url), url.scheme?.lowercased() == "https",
              AssetDownloader.isAllowed(url) else { throw .badURL }
        return url
    }

    private struct Found: Decodable {
        struct Sound: Decodable { var id: String; var name: String?; var duration: Double? }
        var data: [Sound]
    }
    private struct Stream: Decodable {
        struct Address: Decodable { var stream_url: String }
        var data: Address
    }
}

/// Openverse sounds, CC0 only. Without an account it answers 10 searches a day, so it is only asked when nothing else helps.
public struct OpenverseSoundClient: SoundSearchClient {
    public static let service = "openverse"
    static let endpoint = "https://api.openverse.org/v1/audio/"
    private let request: MeteredRequest

    public init(ledger: UsageLedger, project: String?, transport: any HTTPTransport = URLSessionTransport()) {
        request = MeteredRequest(transport: transport, ledger: ledger, project: project, service: "openverse.search", unit: "call", name: "openverse")
    }

    public func search(_ query: String, limit: Int) async throws(SearchError) -> [SoundCandidate] {
        // Its own category filter leaves out nearly every effect: most have none.
        let data = try await request.get(Self.endpoint, query: [("q", query), ("license", "cc0"), ("page_size", String(min(max(1, limit), 20)))])
        return try request.decode(Found.self, from: data).results.compactMap { sound in
            guard LotsOfSoundsClient.isSafe(sound.id), sound.license == "cc0", let url = sound.url else { return nil }
            return SoundCandidate(id: sound.id, service: Self.service, title: sound.title ?? sound.id, seconds: (sound.duration ?? 0) / 1000,
                                  pageURL: sound.foreign_landing_url, license: "CC0 1.0", url: url)
        }
    }

    public func file(of sound: SoundCandidate) async throws(SearchError) -> URL {
        guard let url = sound.url.flatMap(URL.init(string:)).flatMap(AssetDownloader.secured), AssetDownloader.isAllowed(url) else { throw .badURL }
        return url
    }

    private struct Found: Decodable {
        struct Sound: Decodable { var id: String; var title: String?; var url: String?; var foreign_landing_url: String?; var license: String?; var duration: Double? }
        var results: [Sound]
    }
}
