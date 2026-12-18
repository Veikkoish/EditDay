import EditDayCore
import Foundation
import Network
import Synchronization
import Testing
@testable import EditDayServices

/// A one-request HTTP server on 127.0.0.1. Records the body of one POST and answers 200, or never reads at all.
private final class TinyServer: Sendable {
    private struct State {
        var head = ""
        var body = Data()
        var connections: [NWConnection] = []
    }
    private let listener: NWListener
    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "test.tiny-server")
    private let silent: Bool

    init(silent: Bool = false) throws {
        self.silent = silent
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    var body: Data { state.withLock { $0.body } }
    var head: String { state.withLock { $0.head } }

    func start() async -> URL? {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.state.withLock { $0.connections.append(connection) }
            connection.start(queue: self.queue)
            if !self.silent { self.read(connection, buffer: Data()) }
        }
        let done = Mutex(false)
        let ready: Bool = await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { state in
                let outcome: Bool? = switch state {
                case .ready: true
                case .failed, .cancelled, .waiting: false
                default: nil
                }
                guard let outcome, done.withLock({ d in defer { d = true }; return !d }) else { return }
                continuation.resume(returning: outcome)
            }
            listener.start(queue: queue)
        }
        guard ready, let port = listener.port?.rawValue else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/upload")
    }

    func stop() {
        listener.cancel()
        state.withLock { $0.connections.forEach { $0.cancel() } }
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let split = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<split.lowerBound], as: UTF8.self)
                let length = head.lowercased().split(separator: "\r\n")
                    .first { $0.hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                if buffer.count - split.upperBound >= length {
                    let body = Data(buffer[split.upperBound...])
                    self.state.withLock { $0.head = head; $0.body = body }
                    let reply = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
                    connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in })
                    return
                }
            }
            if complete || error != nil { return connection.cancel() }
            self.read(connection, buffer: buffer)
        }
    }
}

@Suite(.serialized) struct SocialStreamTests {
    private func makeFile(_ sb: SearchSandbox, bytes: Int) throws -> (URL, Data) {
        var data = Data(count: bytes)
        for i in stride(from: 0, to: bytes, by: 97) { data[i] = UInt8(truncatingIfNeeded: i / 97) }
        let url = sb.root.appendingPathComponent("video.mp4")
        try data.write(to: url)
        return (url, data)
    }

    @Test(.timeLimit(.minutes(1))) func sendsTheRangeFromANonzeroOffset() async throws {
        let sb = try SearchSandbox()
        let (file, data) = try makeFile(sb, bytes: 3_500_000)
        let server = try TinyServer()
        defer { server.stop() }
        let url = try #require(await server.start())
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let handle = try FileHandle(forReadingFrom: file)
        let offset: Int64 = 1_234_567
        let last = Mutex<Int64>(0)
        let response = try await URLSessionSocialTransport().uploadStream(
            request, file: handle, offset: offset, length: Int64(data.count) - offset
        ) { sent in last.withLock { $0 = sent } }
        #expect(response.status == 200)
        #expect(server.body == data.subdata(in: Int(offset)..<data.count))
        #expect(server.head.lowercased().contains("content-length: \(data.count - Int(offset))"))
        #expect(!server.head.lowercased().contains("transfer-encoding"))
        #expect(last.withLock { $0 } == Int64(data.count) - offset)
    }

    @Test(.timeLimit(.minutes(1))) func cancellationMidStream() async throws {
        let sb = try SearchSandbox()
        let (file, data) = try makeFile(sb, bytes: 40_000_000)
        let server = try TinyServer(silent: true)
        defer { server.stop() }
        let url = try #require(await server.start())
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let prepared = request
        let task = Task { () -> SocialError? in
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            do throws(SocialError) {
                _ = try await URLSessionSocialTransport().uploadStream(
                    prepared, file: handle, offset: 0, length: Int64(data.count)) { _ in }
                return nil
            } catch { return error }
        }
        try await Task.sleep(for: .milliseconds(400))
        task.cancel()
        #expect(await task.value == .cancelled)
    }

    @Test(.timeLimit(.minutes(1))) func aShrunkFileIsAnIOError() async throws {
        let sb = try SearchSandbox()
        let (file, data) = try makeFile(sb, bytes: 4_000_000)
        let handle = try FileHandle(forReadingFrom: file)
        #expect(truncate(file.path, 1_000_000) == 0)
        let server = try TinyServer()
        defer { server.stop() }
        let url = try #require(await server.start())
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        await #expect(throws: SocialError.io("the render file changed while uploading")) {
            _ = try await URLSessionSocialTransport().uploadStream(
                request, file: handle, offset: 0, length: Int64(data.count)) { _ in }
        }
    }
}

@Suite struct SocialSharedTests {
    private func get(_ url: String) async throws -> Int {
        let (_, response) = try await URLSession(configuration: .ephemeral).data(from: try #require(URL(string: url)))
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    @Test(.timeLimit(.minutes(1))) func receiverWithPathAndAdvertisedHost() async throws {
        let receiver = try LoopbackReceiver(state: "s1", path: "/callback/", redirectHost: "localhost", serviceName: "Instagram")
        try await receiver.start()
        let uri = receiver.redirectURI
        let port = try #require(URLComponents(string: uri)?.port)
        #expect(uri == "http://localhost:\(port)/callback/")
        let base = "http://127.0.0.1:\(port)"
        #expect(try await get("\(base)/?code=x&state=s1") == 404)
        #expect(try await get("\(base)/callback/?code=x&state=wrong") == 400)
        async let code = receiver.waitForCode(timeout: .seconds(10))
        #expect(try await get("\(base)/callback/?code=abc%2A1&state=s1") == 200)
        #expect(try await code == "abc*1")
    }

    @Test(.timeLimit(.minutes(1))) func fixedPortAndPortBusy() async throws {
        let first = try LoopbackReceiver(state: "a")
        try await first.start()
        let port = UInt16(try #require(URLComponents(string: first.redirectURI)?.port))
        let expected = YouTubeError.io("port \(port) is in use; close the other sign-in")
        await #expect(throws: expected) {
            let second = try LoopbackReceiver(state: "b", port: port, path: "/callback/", redirectHost: "localhost")
            defer { second.cancel() }
            try await second.start()
        }
        first.cancel()

        // Once it is free, the same fixed port is what gets advertised.
        var bound: String?
        for _ in 0..<40 {
            let receiver = try LoopbackReceiver(state: "c", port: port, path: "/callback/", redirectHost: "localhost")
            do {
                try await receiver.start()
                bound = receiver.redirectURI
                receiver.cancel()
                break
            } catch {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        #expect(bound == "http://localhost:\(port)/callback/")
    }

    @Test func publishKeysPreferSecretsThenTheFile() throws {
        let sb = try SearchSandbox()
        try FileManager.default.createDirectory(at: sb.paths.secretsDir, withIntermediateDirectories: true)
        try Data("META_APP_ID=from-file\nMETA_APP_SECRET=file-secret\n".utf8)
            .write(to: sb.paths.secretsDir.appendingPathComponent("publish.env"))
        let keys = PublishKeys(paths: sb.paths, secrets: sb.secrets(["META_APP_ID": "from-env"]))
        #expect(keys.value(for: "META_APP_ID") == "from-env")
        #expect(try keys.require("META_APP_SECRET") == "file-secret")
        #expect(keys.source(for: "META_APP_SECRET") == "secrets/publish.env")
        let missing = #expect(throws: SocialError.self) { try keys.require("TIKTOK_CLIENT_KEY") }
        #expect(missing?.message.contains("publish.env") == true)
    }

    @Test func secretFileIsOwnerOnly() throws {
        let sb = try SearchSandbox()
        let store = SecretFileStore<[String: String]>(file: sb.paths.secretsDir.appendingPathComponent("sub/x.json"))
        try store.save(["a": "b"])
        #expect(store.load() == ["a": "b"])
        let attributes = try FileManager.default.attributesOfItem(atPath: store.file.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        let dir = try FileManager.default.attributesOfItem(atPath: store.file.deletingLastPathComponent().path)
        #expect(dir[.posixPermissions] as? Int == 0o700)
        try store.delete()
        #expect(store.load() == nil)
    }

    @Test func fileLockTimesOutWhileHeld() async throws {
        let sb = try SearchSandbox()
        let url = sb.root.appendingPathComponent("x.lock")
        var held: FileLock? = try await FileLock.acquire(at: url)
        await #expect(throws: SocialError.inFlight) { _ = try await FileLock.acquire(at: url, timeout: .milliseconds(150)) }
        withExtendedLifetime(held) {}
        held = nil
        _ = try await FileLock.acquire(at: url, timeout: .milliseconds(500))
    }
}
