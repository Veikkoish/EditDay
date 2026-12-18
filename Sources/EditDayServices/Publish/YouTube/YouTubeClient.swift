import Foundation

public struct YouTubeChannel: Sendable, Equatable {
    public var id: String
    public var title: String
}

public struct YouTubeVideoMetadata: Sendable, Equatable {
    public var title: String
    public var description: String
    /// `private`, `unlisted` or `public`.
    public var privacy: String

    public init(title: String, description: String, privacy: String) {
        self.title = title; self.description = description; self.privacy = privacy
    }
}

public struct YouTubeUploadedVideo: Sendable, Equatable {
    public var id: String
    /// The privacy YouTube returned (may differ from the requested one).
    public var privacy: String?
}

public enum YouTubeUploadStatus: Sendable, Equatable {
    case incomplete(next: Int64)
    case done(YouTubeUploadedVideo)
    case expired
}

/// The resumable session URI. It is a capability: printing it shows nothing.
public struct YouTubeSessionURI: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    let url: URL

    /// Only https Google API URLs are accepted, since the access token is sent there.
    public init?(_ string: String) {
        guard let url = URL(string: string), url.scheme == "https", let host = url.host()?.lowercased(),
              host == "googleapis.com" || host.hasSuffix(".googleapis.com") else { return nil }
        self.url = url
    }

    public init(from decoder: any Decoder) throws {
        let string = try decoder.singleValueContainer().decode(String.self)
        guard let value = YouTubeSessionURI(string) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "invalid session URI"))
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(url.absoluteString)
    }

    public var description: String { "YouTubeSessionURI(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

public struct YouTubeClient: Sendable {
    /// Returns a usable access token; `true` forces a refresh.
    public typealias TokenProvider = @Sendable (Bool) async throws(YouTubeError) -> String

    let transport: any GoogleTransport
    let token: TokenProvider
    let chunkSize: Int
    let sleep: @Sendable (Duration) async throws -> Void
    static let backoff = [1, 2, 4, 8, 16]

    public init(transport: any GoogleTransport, chunkSize: Int = 8 * 1024 * 1024,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                token: @escaping TokenProvider) {
        self.transport = transport; self.chunkSize = chunkSize; self.sleep = sleep; self.token = token
    }

    public func channel() async throws(YouTubeError) -> YouTubeChannel {
        guard let url = URL(string: "https://www.googleapis.com/youtube/v3/channels?part=snippet&mine=true") else {
            throw .badResponse("bad endpoint")
        }
        let response = try await authorized(URLRequest(url: url))
        guard response.status == 200 else { throw Self.failure(response) }
        let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]
        guard let item = (json?["items"] as? [[String: Any]])?.first, let id = item["id"] as? String,
              let title = (item["snippet"] as? [String: Any])?["title"] as? String else {
            throw .setup("This Google account has no YouTube channel. Connect again with an account that has one.")
        }
        return YouTubeChannel(id: id, title: title)
    }

    public func startUpload(_ metadata: YouTubeVideoMetadata, fileSize: Int64) async throws(YouTubeError) -> YouTubeSessionURI {
        guard let url = URL(string: "https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&part=snippet,status") else {
            throw .badResponse("bad endpoint")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue(String(fileSize), forHTTPHeaderField: "X-Upload-Content-Length")
        request.setValue("video/mp4", forHTTPHeaderField: "X-Upload-Content-Type")
        let body: [String: Any] = [
            "snippet": ["title": metadata.title, "description": metadata.description, "categoryId": "22"],
            "status": ["privacyStatus": metadata.privacy, "selfDeclaredMadeForKids": false],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { throw .badResponse("cannot encode metadata") }
        request.httpBody = data
        let response = try await authorized(request)
        guard response.status == 200 else { throw Self.failure(response) }
        guard let location = response.headers["location"], let uri = YouTubeSessionURI(location) else {
            throw .badResponse("no upload location")
        }
        return uri
    }

    public func queryUpload(_ session: YouTubeSessionURI, fileSize: Int64) async throws(YouTubeError) -> YouTubeUploadStatus {
        var request = URLRequest(url: session.url)
        request.httpMethod = "PUT"
        request.setValue("bytes */\(fileSize)", forHTTPHeaderField: "Content-Range")
        let response = try await authorized(request)
        return try Self.status(of: response, fileSize: fileSize)
    }

    /// Uploads from `offset` to the end and returns the created video.
    public func uploadChunks(
        _ session: YouTubeSessionURI, file: FileHandle, fileSize: Int64, from offset: Int64,
        verify: @Sendable () throws(YouTubeError) -> Void = {},
        progress: @Sendable (Double) -> Void
    ) async throws(YouTubeError) -> YouTubeUploadedVideo {
        var next = offset
        var failures = 0
        var needsQuery = false
        while true {
            if Task.isCancelled { throw .cancelled }
            var failure: YouTubeError
            do throws(YouTubeError) {
                let status: YouTubeUploadStatus
                if needsQuery || next >= fileSize {
                    status = try await queryUpload(session, fileSize: fileSize)
                } else {
                    let length = Int(min(Int64(chunkSize), fileSize - next))
                    try verify()
                    status = try await putChunk(session, file: file, fileSize: fileSize, offset: next, length: length)
                }
                switch status {
                case .done(let video):
                    progress(1)
                    return video
                case .expired:
                    throw YouTubeError.sessionExpired
                case .incomplete(let reported):
                    let advanced = reported > next
                    next = reported
                    progress(fileSize > 0 ? Double(next) / Double(fileSize) : 0)
                    if advanced {
                        failures = 0
                        needsQuery = false
                        continue
                    }
                    // A query that shows where to resume is fine; a chunk that moved nothing counts as a failure.
                    if needsQuery { needsQuery = false; continue }
                    failure = .badResponse("the upload made no progress")
                }
            } catch {
                failure = error
            }
            switch failure {
            case .network, .badResponse: break
            case .http(let code) where code >= 500 || code == 429: break
            default: throw failure
            }
            guard failures < Self.backoff.count else { throw failure }
            do { try await sleep(.seconds(Self.backoff[failures])) } catch { throw .cancelled }
            failures += 1
            needsQuery = true
        }
    }

    private func putChunk(
        _ session: YouTubeSessionURI, file: FileHandle, fileSize: Int64, offset: Int64, length: Int
    ) async throws(YouTubeError) -> YouTubeUploadStatus {
        var request = URLRequest(url: session.url)
        request.httpMethod = "PUT"
        request.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        request.setValue("bytes \(offset)-\(offset + Int64(length) - 1)/\(fileSize)", forHTTPHeaderField: "Content-Range")
        var response = try await transport.upload(try await authorize(request, force: false),
                                                  from: file, offset: offset, length: length)
        if response.status == 401 {
            response = try await transport.upload(try await authorize(request, force: true),
                                                  from: file, offset: offset, length: length)
            if response.status == 401 { throw .reconnectRequired }
        }
        return try Self.status(of: response, fileSize: fileSize)
    }

    private func authorize(_ request: URLRequest, force: Bool) async throws(YouTubeError) -> URLRequest {
        var request = request
        request.setValue("Bearer \(try await token(force))", forHTTPHeaderField: "Authorization")
        return request
    }

    private func authorized(_ request: URLRequest) async throws(YouTubeError) -> GoogleResponse {
        var response = try await transport.send(try await authorize(request, force: false), maxBytes: 1_048_576)
        if response.status == 401 {
            response = try await transport.send(try await authorize(request, force: true), maxBytes: 1_048_576)
            if response.status == 401 { throw .reconnectRequired }
        }
        return response
    }

    static func status(of response: GoogleResponse, fileSize: Int64) throws(YouTubeError) -> YouTubeUploadStatus {
        switch response.status {
        case 308:
            guard let range = response.headers["range"] else { return .incomplete(next: 0) }
            guard let last = range.split(separator: "-").last.flatMap({ Int64($0) }), last >= 0, last < fileSize else {
                throw .badResponse("invalid Range header")
            }
            return .incomplete(next: last + 1)
        case 200, 201:
            let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]
            guard let id = json?["id"] as? String, isVideoID(id) else { throw .badResponse("no video id") }
            let privacy = (json?["status"] as? [String: Any])?["privacyStatus"] as? String
            return .done(YouTubeUploadedVideo(id: id, privacy: privacy.flatMap {
                ["private", "unlisted", "public"].contains($0) ? $0 : nil
            }))
        case 404, 410: return .expired
        default: throw failure(response)
        }
    }

    static func isVideoID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// Maps a failed response. Only known reason codes are used; the body is never quoted.
    static func failure(_ response: GoogleResponse) -> YouTubeError {
        if response.status == 403 || response.status == 400 {
            let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]
            let errors = (json?["error"] as? [String: Any])?["errors"] as? [[String: Any]] ?? []
            let reasons = errors.compactMap { $0["reason"] as? String }
            if reasons.contains("quotaExceeded") { return .quotaExceeded }
            if reasons.contains("uploadLimitExceeded") { return .uploadLimitExceeded }
        }
        return .http(status: response.status)
    }
}
