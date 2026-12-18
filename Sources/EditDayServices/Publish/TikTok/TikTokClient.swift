import Foundation

public struct TikTokPostStatus: Sendable, Equatable {
    public var status: String
    public var uploadedBytes: Int64
    /// Sanitized `fail_reason`.
    public var failReason: String

    public var delivered: Bool { status == "SEND_TO_USER_INBOX" || status == "PUBLISH_COMPLETE" }
    public var failed: Bool { status == "FAILED" }
}

/// Inbox init, chunk PUTs and status fetch.
public struct TikTokClient: Sendable {
    let transport: any SocialTransport
    /// Returns a bearer token; receives the token TikTok just rejected, if any.
    let token: @Sendable (_ rejected: String?) async throws(SocialError) -> String

    public init(transport: any SocialTransport,
                token: @escaping @Sendable (_ rejected: String?) async throws(SocialError) -> String) {
        self.transport = transport; self.token = token
    }

    public func initUpload(_ plan: TikTokChunkPlan) async throws(SocialError) -> (publishId: String, url: TikTokUploadURL) {
        let data = try await api("post/publish/inbox/video/init/", [
            "source_info": [
                "source": "FILE_UPLOAD", "video_size": plan.size, "chunk_size": plan.chunkSize, "total_chunk_count": plan.count,
            ] as [String: any Sendable],
        ])
        guard let id = data["publish_id"] as? String, !id.isEmpty else { throw .remote(code: "no publish id") }
        guard let url = (data["upload_url"] as? String).flatMap(TikTokUploadURL.init) else {
            throw .remote(code: "no usable https upload address")
        }
        return (id, url)
    }

    public func status(publishId: String) async throws(SocialError) -> TikTokPostStatus {
        let data = try await api("post/publish/status/fetch/", ["publish_id": publishId])
        guard let status = data["status"] as? String else { throw .remote(code: "no status") }
        return TikTokPostStatus(status: SocialError.sanitizedCode(status),
                                uploadedBytes: (data["uploaded_bytes"] as? NSNumber)?.int64Value ?? 0,
                                failReason: SocialError.sanitizedCode(data["fail_reason"] as? String ?? ""))
    }

    /// Sends one chunk and returns the HTTP status. No `Authorization`: the URL itself is the capability.
    public func put(_ url: TikTokUploadURL, file: FileHandle, plan: TikTokChunkPlan, index: Int) async throws(SocialError) -> Int {
        guard let target = URL(string: url.value) else { throw .remote(code: "no usable https upload address") }
        let range = plan.range(index)
        let length = Int(range.upperBound - range.lowerBound)
        var request = URLRequest(url: target)
        request.httpMethod = "PUT"
        request.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        request.setValue(String(length), forHTTPHeaderField: "Content-Length")
        request.setValue("bytes \(range.lowerBound)-\(range.upperBound - 1)/\(plan.size)", forHTTPHeaderField: "Content-Range")
        return try await transport.upload(request, from: file, offset: range.lowerBound, length: length).status
    }

    private func api(_ path: String, _ body: [String: any Sendable], retried: String? = nil) async throws(SocialError) -> [String: Any] {
        let bearer = try await token(retried)
        guard let url = URL(string: "\(TikTokOAuth.api)/\(path)"),
              let payload = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else {
            throw .invalid("cannot build the TikTok request")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = payload
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        let response = try await transport.send(request, maxBytes: 1 << 20)
        let json = response.json
        let code = SocialError.sanitizedCode((json?["error"] as? [String: Any])?["code"] as? String ?? "")
        if response.status == 401 || code == "access_token_invalid" {
            guard retried == nil else { throw .reconnect }
            return try await api(path, body, retried: bearer)
        }
        guard (200..<300).contains(response.status), code == "ok" || code.isEmpty else {
            throw .remote(code: code.isEmpty ? "HTTP \(response.status)" : "HTTP \(response.status), \(code)")
        }
        guard let data = json?["data"] as? [String: Any] else { throw .remote(code: "HTTP \(response.status), no data") }
        return data
    }
}
