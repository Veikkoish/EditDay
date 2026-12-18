import Foundation

public struct SocialResponse: Sendable {
    public var status: Int
    /// Header names are lowercased.
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status; self.headers = headers; self.body = body
    }

    public var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
}

/// The network seam of the Instagram and TikTok clients. Errors carry codes only, never URLs or headers.
public protocol SocialTransport: Sendable {
    func send(_ request: URLRequest, maxBytes: Int) async throws(SocialError) -> SocialResponse
    /// Sends `length` bytes of `file` starting at `offset` as the body. Only this range is read into memory.
    func upload(_ request: URLRequest, from file: FileHandle, offset: Int64, length: Int) async throws(SocialError) -> SocialResponse
    /// Sends `length` bytes of `file` starting at `offset` as a streamed body. `progress` gets the bytes handed over so far.
    func uploadStream(_ request: URLRequest, file: FileHandle, offset: Int64, length: Int64,
                      progress: @escaping @Sendable (Int64) -> Void) async throws(SocialError) -> SocialResponse
}

public struct URLSessionSocialTransport: SocialTransport {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        self.init(configuration: configuration)
    }

    init(configuration: URLSessionConfiguration) {
        session = URLSession(configuration: configuration, delegate: RefuseAllRedirects(), delegateQueue: nil)
    }

    public func send(_ request: URLRequest, maxBytes: Int) async throws(SocialError) -> SocialResponse {
        do {
            let (data, response) = try await session.data(for: request)
            guard data.count <= maxBytes else { throw SocialError.remote(code: "response too large") }
            return try Self.wrap(data, response)
        } catch { throw Self.map(error) }
    }

    public func upload(_ request: URLRequest, from file: FileHandle, offset: Int64, length: Int) async throws(SocialError) -> SocialResponse {
        let chunk: Data
        do {
            try file.seek(toOffset: UInt64(offset))
            chunk = try file.read(upToCount: length) ?? Data()
        } catch { throw .io("cannot read the render file") }
        guard chunk.count == length else { throw .io("the render file changed while uploading") }
        do {
            let (data, response) = try await session.upload(for: request, from: chunk)
            return try Self.wrap(data, response)
        } catch { throw Self.map(error) }
    }

    public func uploadStream(
        _ request: URLRequest, file: FileHandle, offset: Int64, length: Int64,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws(SocialError) -> SocialResponse {
        if Task.isCancelled { throw .cancelled }
        guard let pump = StreamPump(file: file, offset: offset, length: length, progress: progress) else {
            throw .io("cannot read the render file")
        }
        var request = request
        request.httpBodyStream = pump.takeInput()
        request.setValue(String(length), forHTTPHeaderField: "Content-Length")
        let session = session
        let prepared = request
        let task = Task { try await session.data(for: prepared) }
        pump.start { task.cancel() }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            pump.cancel()
            task.cancel()
        }
        pump.cancel()
        if let failure = pump.failure { throw failure }
        if Task.isCancelled { throw .cancelled }
        do {
            let (data, response) = try result.get()
            return try Self.wrap(data, response)
        } catch { throw Self.map(error) }
    }

    private static func wrap(_ data: Data, _ response: URLResponse) throws(SocialError) -> SocialResponse {
        guard let http = response as? HTTPURLResponse else { throw .remote(code: "non-HTTP response") }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String { headers[key.lowercased()] = value }
        }
        return SocialResponse(status: http.statusCode, headers: headers, body: data)
    }

    private static func map(_ error: any Error) -> SocialError {
        if let error = error as? SocialError { return error }
        if error is CancellationError { return .cancelled }
        if let error = error as? URLError {
            return error.code == .cancelled ? .cancelled : .network(code: error.code.rawValue)
        }
        return .network(code: 0)
    }
}

/// Refuses every redirect: `Authorization` and capability URLs must never be forwarded.
private final class RefuseAllRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}
