import EditDayCore
import Foundation

public enum AssetMediaType: String, Codable, Sendable { case photo, video }

/// One search result that `eday assets fetch <n>` can download. Never contains API keys.
public struct AssetCandidate: Codable, Sendable, Equatable {
    public var id: String
    public var service: String
    public var title: String
    public var url: String
    public var thumbURL: String?
    public var pageURL: String?
    public var width: Int?
    public var height: Int?
    public var license: String?
    public var attribution: String?
    public var mediaType: AssetMediaType

    public init(
        id: String, service: String, title: String, url: String, thumbURL: String? = nil, pageURL: String? = nil,
        width: Int? = nil, height: Int? = nil, license: String? = nil, attribution: String? = nil,
        mediaType: AssetMediaType
    ) {
        self.id = id; self.service = service; self.title = title; self.url = url
        self.thumbURL = thumbURL; self.pageURL = pageURL; self.width = width; self.height = height
        self.license = license; self.attribution = attribution; self.mediaType = mediaType
    }
}

/// Errors of the search clients and the downloader. Messages never contain request URLs or keys.
public enum SearchError: Error, Equatable, Sendable {
    case missingKey(String)
    case ledger(UsageError)
    case http(service: String, status: Int)
    case rateLimited(service: String, minutes: Int)
    case offline
    case timedOut
    case cancelled
    /// The app may only load from https addresses.
    case insecure
    case transport(String)
    case decode(service: String)
    case tooLarge(maxBytes: Int)
    case unsupportedType
    case notSound
    case badURL
    case io(String)

    public var message: String {
        switch self {
        case .missingKey(let name): "\(name) is not set (see eday doctor); or try --source openverse"
        case .ledger(let e): "usage ledger: \(e)"
        case .rateLimited(let s, let minutes): "\(s) rate limit, try again in \(minutes) min"
        case .http(let s, let status): "\(s) returned HTTP \(status)"
        case .offline: "no internet connection"
        case .timedOut: "the server took too long to answer; try again"
        case .cancelled: "cancelled"
        case .insecure: "the site offers no secure (https) download"
        case .transport(let m): m
        case .decode(let s): "\(s): unexpected response format"
        case .tooLarge(let max): "file is larger than \(max / 1_000_000) MB"
        case .unsupportedType: "not a supported image or video file"
        case .notSound: "not a sound file this Mac can play"
        case .badURL: "asset URL is not a public http(s) URL"
        case .io(let m): m
        }
    }
}

public protocol MediaSearchClient: Sendable {
    func search(_ query: String, limit: Int) async throws(SearchError) -> [AssetCandidate]
}
