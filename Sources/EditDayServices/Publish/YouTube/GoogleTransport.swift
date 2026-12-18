import Foundation

public struct GoogleResponse: Sendable {
    public var status: Int
    /// Header names are lowercased.
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status; self.headers = headers; self.body = body
    }
}

/// The network seam of the YouTube client. Errors carry codes only, never URLs or headers.
public protocol GoogleTransport: Sendable {
    func send(_ request: URLRequest, maxBytes: Int) async throws(YouTubeError) -> GoogleResponse
    /// Sends `length` bytes of `file` starting at `offset` as the request body. Only this range is read into memory.
    func upload(_ request: URLRequest, from file: FileHandle, offset: Int64, length: Int) async throws(YouTubeError) -> GoogleResponse
}

public struct URLSessionGoogleTransport: GoogleTransport {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        session = URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
    }

    public func send(_ request: URLRequest, maxBytes: Int) async throws(YouTubeError) -> GoogleResponse {
        do {
            let (data, response) = try await session.data(for: request)
            guard data.count <= maxBytes else { throw YouTubeError.badResponse("response too large") }
            return try Self.wrap(data, response)
        } catch { throw Self.map(error) }
    }

    public func upload(_ request: URLRequest, from file: FileHandle, offset: Int64, length: Int) async throws(YouTubeError) -> GoogleResponse {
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

    private static func wrap(_ data: Data, _ response: URLResponse) throws(YouTubeError) -> GoogleResponse {
        guard let http = response as? HTTPURLResponse else { throw .badResponse("non-HTTP response") }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String { headers[key.lowercased()] = value }
        }
        return GoogleResponse(status: http.statusCode, headers: headers, body: data)
    }

    private static func map(_ error: any Error) -> YouTubeError {
        if let error = error as? YouTubeError { return error }
        if error is CancellationError { return .cancelled }
        if let error = error as? URLError {
            return error.code == .cancelled ? .cancelled : .network(error.code.rawValue)
        }
        return .network(0)
    }
}

/// Refuses every redirect: a resumable 308 must reach the caller, and `Authorization` must never be forwarded.
private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}
