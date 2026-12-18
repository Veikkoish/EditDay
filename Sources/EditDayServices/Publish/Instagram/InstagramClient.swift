import Foundation

public struct InstagramContainer: Sendable, Equatable {
    public var id: String
    public var uri: InstagramUploadURI
}

public struct InstagramContainerStatus: Sendable, Equatable {
    public enum Code: String, Sendable {
        case inProgress = "IN_PROGRESS", finished = "FINISHED", error = "ERROR", expired = "EXPIRED", published = "PUBLISHED"
        case unknown
    }

    public var code: Code
    /// Sanitized `status` text (carries the subcode of an `ERROR`).
    public var detail: String
    /// From `video_status`; nil when Meta does not report it.
    public var bytesTransferred: Int64?

    public init(code: Code, detail: String = "", bytesTransferred: Int64? = nil) {
        self.code = code; self.detail = detail; self.bytesTransferred = bytesTransferred
    }
}

public enum InstagramTokenKind: Sendable { case user, page }

/// The Reels publishing calls, for one account.
public struct InstagramClient: Sendable {
    /// Which token publishes. Whether Meta wants the Page token instead is a live-test item.
    public static let publishTokenKind = InstagramTokenKind.user

    let transport: any SocialTransport
    let appSecret: String
    let token: String
    public let igUserId: String

    public init(transport: any SocialTransport, appSecret: String, session: InstagramToken, account: InstagramAccount,
                kind: InstagramTokenKind = InstagramClient.publishTokenKind) {
        self.transport = transport; self.appSecret = appSecret
        token = kind == .user ? session.userToken : account.pageToken
        igUserId = account.igUserId
    }

    private func call(_ method: String, _ path: String, _ fields: [(String, String)]) async throws(SocialError) -> SocialResponse {
        let request = try GraphAPI.request(method, path: path, fields: fields, token: token, appSecret: appSecret)
        return try await transport.send(request, maxBytes: 1 << 20)
    }

    /// Throws when the account has used up its API posts of the last 24 hours.
    public func checkPublishingLimit() async throws(SocialError) {
        let json = try GraphAPI.object(try await call("GET", "\(igUserId)/content_publishing_limit", [("fields", "quota_usage,config")]))
        guard let entry = (json["data"] as? [[String: Any]])?.first,
              let usage = (entry["quota_usage"] as? NSNumber)?.intValue,
              let total = ((entry["config"] as? [String: Any])?["quota_total"] as? NSNumber)?.intValue else { return }
        guard usage < total else {
            throw .invalid("Instagram's publishing limit is reached (\(usage) of \(total) posts in 24 hours). Try again later.")
        }
    }

    public func createContainer(caption: String, shareToFeed: Bool) async throws(SocialError) -> InstagramContainer {
        let json = try GraphAPI.object(try await call("POST", "\(igUserId)/media", [
            ("media_type", "REELS"), ("upload_type", "resumable"), ("caption", caption),
            ("share_to_feed", shareToFeed ? "true" : "false"),
        ]))
        guard let id = json["id"] as? String, MetaOAuth.isID(id) else { throw .remote(code: "no container id") }
        guard let uri = (json["uri"] as? String).flatMap(InstagramUploadURI.init) else {
            throw .remote(code: "no usable upload address")
        }
        return InstagramContainer(id: id, uri: uri)
    }

    /// One POST of the file from `offset` to its end, streamed.
    public func uploadBytes(_ uri: InstagramUploadURI, file: FileHandle, offset: Int64, size: Int64,
                            progress: @escaping @Sendable (Int64) -> Void) async throws(SocialError) {
        guard let url = URL(string: uri.value) else { throw .remote(code: "no usable upload address") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(String(offset), forHTTPHeaderField: "offset")
        request.setValue(String(size), forHTTPHeaderField: "file_size")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let response = try await transport.uploadStream(request, file: file, offset: offset, length: size - offset, progress: progress)
        guard response.status == 200 else {
            if response.status == 401 { throw .reconnect }
            throw .remote(code: "upload HTTP \(response.status)")
        }
        guard response.json?["success"] as? Bool != false else { throw .remote(code: "upload not accepted") }
    }

    public func containerStatus(_ id: String) async throws(SocialError) -> InstagramContainerStatus {
        guard MetaOAuth.isID(id) else { throw .invalid("the saved Instagram container id is invalid") }
        var response = try await call("GET", id, [("fields", "id,status,status_code,video_status")])
        // `video_status` is not in every reference; code 100 is "nonexisting field".
        if response.status == 400, let failure = GraphAPI.failure(in: response), failure.code == 100, failure.subcode != 33 {
            response = try await call("GET", id, [("fields", "id,status,status_code")])
        }
        let json = try GraphAPI.object(response)
        let code = (json["status_code"] as? String).flatMap(InstagramContainerStatus.Code.init) ?? .unknown
        let phase = (json["video_status"] as? [String: Any])?["uploading_phase"] as? [String: Any]
        return InstagramContainerStatus(
            code: code, detail: SocialError.sanitizedCode(json["status"] as? String ?? ""),
            bytesTransferred: (phase?["bytes_transferred"] as? NSNumber)?.int64Value)
    }

    /// The irreversible step. Returns the media id. Throws `.unknownOutcome` for every answer that does not prove
    /// nothing was posted: network errors, cancellation, 5xx, transient errors and unreadable bodies.
    public func publish(containerId: String) async throws(SocialError) -> String {
        let response: SocialResponse
        do { response = try await call("POST", "\(igUserId)/media_publish", [("creation_id", containerId)]) } catch {
            throw .unknownOutcome
        }
        if (200..<300).contains(response.status) {
            guard let id = response.json?["id"] as? String, MetaOAuth.isID(id) else { throw .unknownOutcome }
            return id
        }
        guard (400..<500).contains(response.status), let failure = GraphAPI.failure(in: response),
              let code = failure.code, !failure.transient, code != 1, code != 2 else { throw .unknownOutcome }
        throw GraphAPI.error(for: response)
    }

    public func permalink(mediaId: String) async throws(SocialError) -> String? {
        let json = try GraphAPI.object(try await call("GET", mediaId, [("fields", "permalink,shortcode")]))
        guard let link = json["permalink"] as? String, let url = URLComponents(string: link), url.scheme == "https",
              let host = url.host?.lowercased(), host == "instagram.com" || host.hasSuffix(".instagram.com") else { return nil }
        return link
    }
}
