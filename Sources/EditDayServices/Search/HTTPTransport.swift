import Foundation

/// A fully read HTTP response.
public struct HTTPResponse: Sendable {
    public var status: Int
    public var body: Data
    public var retryAfter: String?
    public init(status: Int, body: Data, retryAfter: String? = nil) {
        self.status = status; self.body = body; self.retryAfter = retryAfter
    }
}

/// The only network seam of the search clients and the downloader. Tests inject a fake.
public protocol HTTPTransport: Sendable {
    /// Performs `request`. Bodies larger than `maxBytes` throw `.tooLarge`. Errors never carry the request URL.
    func send(_ request: URLRequest, maxBytes: Int) async throws(SearchError) -> HTTPResponse
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = URLSession(configuration: .ephemeral)) { self.session = session }

    public func send(_ request: URLRequest, maxBytes: Int) async throws(SearchError) -> HTTPResponse {
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: RedirectGuard())
            guard let http = response as? HTTPURLResponse else { throw SearchError.transport("non-HTTP response") }
            if http.expectedContentLength > Int64(maxBytes) {
                bytes.task.cancel()
                throw SearchError.tooLarge(maxBytes: maxBytes)
            }
            var body = Data()
            if http.expectedContentLength > 0 { body.reserveCapacity(Int(http.expectedContentLength)) }
            var chunk: [UInt8] = []
            chunk.reserveCapacity(65_536)
            for try await byte in bytes {
                chunk.append(byte)
                if chunk.count == 65_536 {
                    body.append(contentsOf: chunk)
                    chunk.removeAll(keepingCapacity: true)
                    if body.count > maxBytes {
                        bytes.task.cancel()
                        throw SearchError.tooLarge(maxBytes: maxBytes)
                    }
                }
            }
            body.append(contentsOf: chunk)
            if body.count > maxBytes { throw SearchError.tooLarge(maxBytes: maxBytes) }
            return HTTPResponse(status: http.statusCode, body: body, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
        } catch let error as SearchError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: throw .offline
            case .timedOut: throw .timedOut
            case .cancelled: throw .cancelled
            case .appTransportSecurityRequiresSecureConnection: throw .insecure
            default: break
            }
            // Only the code: URLError descriptions and userInfo can contain the URL (and so an api_key).
            throw .transport("network error \(error.code.rawValue)")
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .transport("network error")
        }
    }
}

/// Follows redirects to http(s) only, and never to another host (credentials live in headers or the query).
/// Media downloads carry no credentials, so they may change host.
final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    static func allows(original: URLRequest, redirect: URLRequest) -> Bool {
        guard let url = redirect.url, AssetDownloader.isAllowed(url) else { return false }
        let hasSecret = original.value(forHTTPHeaderField: "X-Subscription-Token") != nil
            || original.value(forHTTPHeaderField: "Authorization") != nil
            || original.url?.query()?.contains("api_key=") == true
        guard hasSecret else { return true }
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
        return host == original.url?.host()?.lowercased()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let original = task.originalRequest, Self.allows(original: original, redirect: request) else { return nil }
        return request
    }
}
