import CryptoKit
import Foundation

/// The small calls to the server. Media itself goes through uploads and downloads that can go on later.
public struct InboxClient: Sendable {
    static let mostBytes = 8 << 20
    public let address: URL
    let token: String?
    /// Whether media may go over the mobile network.
    let cellular: Bool
    private let session: URLSession

    public init(address: URL, token: String?, cellular: Bool = true, session: URLSession = InboxClient.session()) {
        self.address = address; self.token = token; self.cellular = cellular; self.session = session
    }

    /// No cookies, no cache, and quick to give up: the server is often off.
    public static func session(patience: Double = 10) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = patience
        configuration.waitsForConnectivity = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    // MARK: - Calls

    public func pair(code: String, name: String) async throws(InboxError) -> InboxPairing {
        try await ask("POST", "v1/pair", ["code": code, "name": name])
    }

    public func projects() async throws(InboxError) -> InboxProjects { let answer: InboxProjects = try await ask("GET", "v1/projects"); return answer.sound }

    public func publish(_ projects: [InboxProject]) async throws(InboxError) {
        let _: Nothing = try await ask("PUT", "v1/projects", ["projects": projects])
    }

    public func want(_ project: InboxProject) async throws(InboxError) {
        let _: InboxProject = try await ask("PUT", "v1/wanted/\(project.id)", ["title": project.title])
    }

    public func made(wanted: String, project: String) async throws(InboxError) {
        let _: Nothing = try await ask("POST", "v1/wanted/\(wanted)/made", ["project": project])
    }

    public func announce(_ file: InboxAnnouncement, id: String) async throws(InboxError) -> InboxProgress { try await ask("PUT", "v1/items/\(id)", file) }

    /// The server reads the whole file again before it answers, which takes a while for a long video.
    public func finish(_ id: String) async throws(InboxError) -> InboxProgress { try await ask("POST", "v1/items/\(id)/finish", Nothing(), patience: 900) }

    /// Takes back a file that is not on the server whole.
    public func stop(_ id: String) async throws(InboxError) { let _: Nothing = try await ask("POST", "v1/items/\(id)/stop", Nothing()) }

    /// Ids of this phone's files that the Mac has.
    public func arrived() async throws(InboxError) -> Set<String> {
        struct Answer: Decodable { var taken: Set<String> }
        let answer: Answer = try await ask("GET", "v1/sent")
        return answer.taken
    }

    public func waiting() async throws(InboxError) -> InboxWaiting {
        let answer: InboxWaiting = try await ask("GET", "v1/items")
        return answer.sound
    }

    public func status() async throws(InboxError) -> InboxStatus { let answer: InboxStatus = try await ask("GET", "v1/status"); return answer.sound }

    public func devices() async throws(InboxError) -> [InboxDevice] {
        struct Answer: Decodable { var devices: [InboxDevice] }
        let answer: Answer = try await ask("GET", "v1/devices")
        return answer.devices.compactMap(\.sound)
    }

    public func revoke(_ device: String) async throws(InboxError) {
        guard device.wholeMatch(of: /[0-9a-f]{16}/) != nil else { throw .badAnswer }
        let _: Nothing = try await ask("POST", "v1/devices/\(device)/revoke", Nothing())
    }

    /// Ends this device's own token.
    public func leave() async throws(InboxError) { let _: Nothing = try await ask("POST", "v1/leave", Nothing()) }

    public func taken(_ id: String) async throws(InboxError) {
        let _: Nothing = try await ask("POST", "v1/items/\(id)/taken", Nothing())
    }

    // MARK: - Requests

    public func request(_ method: String, _ path: String) throws(InboxError) -> URLRequest {
        guard InboxAddress.isPrivate(address) else { throw .badAddress }
        var request = URLRequest(url: address.appending(path: path))
        request.httpMethod = method
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    /// For one part; the body is given to the upload task.
    public func partRequest(_ id: String, number: Int, data: Data) throws(InboxError) -> URLRequest {
        var request = try request("PUT", "v1/items/\(id)/parts/\(number)")
        request.setValue(InboxFile.hex(SHA256.hash(data: data)), forHTTPHeaderField: "X-Part-SHA256")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.allowsCellularAccess = cellular
        return request
    }

    /// `finish` for an upload task, which iOS brings to its end also while the app sleeps. Success means the server has the file for good.
    func finishRequest(_ id: String) throws(InboxError) -> URLRequest {
        var request = try request("POST", "v1/items/\(id)/finish")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.allowsCellularAccess = cellular
        return request
    }

    /// Sends one part now, while somebody waits.
    public func send(part number: Int, _ data: Data, of id: String) async throws(InboxError) {
        var request = try partRequest(id, number: number, data: data)
        request.httpBody = data
        request.timeoutInterval = 120
        _ = try await load(request)
    }

    struct Nothing: Codable {}

    private func ask<Answer: Decodable>(_ method: String, _ path: String, _ body: some Encodable & Sendable, patience: Double? = nil)
        async throws(InboxError) -> Answer
    {
        var request = try request(method, path)
        guard let data = try? JSONEncoder().encode(body) else { throw .badAnswer }
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let patience { request.timeoutInterval = patience }
        return try Self.decode(try await load(request))
    }

    private func ask<Answer: Decodable>(_ method: String, _ path: String) async throws(InboxError) -> Answer {
        try Self.decode(try await load(try request(method, path)))
    }

    private static func decode<Answer: Decodable>(_ data: Data) throws(InboxError) -> Answer {
        do { return try JSONDecoder().decode(Answer.self, from: data) } catch { throw .badAnswer }
    }

    private func load(_ request: URLRequest) async throws(InboxError) -> Data {
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
            guard let http = response as? HTTPURLResponse, (0...Int64(Self.mostBytes)).contains(http.expectedContentLength) else {
                bytes.task.cancel()
                throw InboxError.badAnswer
            }
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            guard http.statusCode == 200 else { throw InboxError.from(status: http.statusCode, body: data) }
            return data
        } catch let error as InboxError { throw error } catch { throw Self.describe(error) }
    }

    /// Never with the address in it.
    public static func describe(_ error: any Error) -> InboxError {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return .cancelled }
        return .unreachable
    }
}

/// The token is for one address: an answer that points elsewhere is not followed. Only for the small calls and downloads: iOS follows redirects of
/// background uploads without asking. Only the paired server can send one, and it has the token already.
public final class NoRedirects: NSObject, URLSessionTaskDelegate {
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? { nil }
}
