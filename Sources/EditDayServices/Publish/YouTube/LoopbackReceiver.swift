import Foundation
import Network
import Synchronization

/// One-shot OAuth redirect listener bound to 127.0.0.1 on an ephemeral port.
public final class LoopbackReceiver: Sendable {
    private struct State {
        var result: Result<String, YouTubeError>?
        var continuation: CheckedContinuation<String, any Error>?
        var port: UInt16 = 0
    }

    private let listener: NWListener
    private let expectedState: String
    private let fixedPort: UInt16
    private let path: String
    private let redirectHost: String
    private let serviceName: String
    private let queue = DispatchQueue(label: "editday.youtube.loopback")
    private let box = Mutex(State())

    /// - Parameters:
    ///   - port: 0 picks an ephemeral port.
    ///   - redirectHost: only advertised in `redirectURI`; the listener always binds 127.0.0.1.
    public init(state: String, port: UInt16 = 0, path: String = "/", redirectHost: String = "127.0.0.1",
                serviceName: String = "YouTube") throws(YouTubeError) {
        expectedState = state
        fixedPort = port
        self.path = path
        self.redirectHost = redirectHost
        self.serviceName = serviceName
        let parameters = NWParameters.tcp
        let endpointPort = port == 0 ? NWEndpoint.Port.any : (NWEndpoint.Port(rawValue: port) ?? .any)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: endpointPort)
        do { listener = try NWListener(using: parameters) } catch {
            throw .io(Self.openFailure(port: port, serviceName: serviceName))
        }
    }

    private static func openFailure(port: UInt16, serviceName: String) -> String {
        port == 0 ? "cannot open a local port for the \(serviceName) sign-in"
            : "port \(port) is in use; close the other sign-in"
    }

    deinit { listener.cancel() }

    var boundHost: NWEndpoint? { listener.parameters.requiredLocalEndpoint }

    public var redirectURI: String { "http://\(redirectHost):\(box.withLock { $0.port })\(path)" }

    /// What a listener state means for `start()`: ready, failed, or nil to keep waiting.
    static func startOutcome(_ state: NWListener.State) -> Bool? {
        switch state {
        case .ready: true
        case .waiting, .failed, .cancelled: false
        default: nil
        }
    }

    public func start() async throws(YouTubeError) {
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        let pending = Mutex<(done: Bool, continuation: CheckedContinuation<Bool, Never>?)>((false, nil))
        let settle: @Sendable (Bool) -> Void = { ready in
            let continuation = pending.withLock { state -> CheckedContinuation<Bool, Never>? in
                state.done = true
                defer { state.continuation = nil }
                return state.continuation
            }
            continuation?.resume(returning: ready)
        }
        let ready: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let alreadyDone = pending.withLock { state in
                    if !state.done { state.continuation = continuation }
                    return state.done
                }
                if alreadyDone { return continuation.resume(returning: false) }
                listener.stateUpdateHandler = { [weak self] state in
                    guard let outcome = Self.startOutcome(state) else { return }
                    if outcome, let port = self?.listener.port?.rawValue { self?.box.withLock { $0.port = port } }
                    settle(outcome)
                }
                listener.start(queue: queue)
            }
        } onCancel: {
            settle(false)
        }
        guard ready, !Task.isCancelled else {
            listener.cancel()
            throw Task.isCancelled ? .cancelled : .io(Self.openFailure(port: fixedPort, serviceName: serviceName))
        }
    }

    public func cancel() { listener.cancel() }

    /// Waits for the authorization code. Always cancels the listener before returning.
    public func waitForCode(timeout: Duration = .seconds(300)) async throws(YouTubeError) -> String {
        defer { listener.cancel() }
        let timer = Task { [weak self] in
            try await Task.sleep(for: timeout)
            self?.finish(.failure(.timedOut))
        }
        defer { timer.cancel() }
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, any Error>) in
                    let early = box.withLock { state -> Result<String, YouTubeError>? in
                        if let result = state.result { return result }
                        state.continuation = continuation
                        return nil
                    }
                    if let early { continuation.resume(with: early.mapError { $0 as any Error }) }
                }
            } onCancel: {
                self.finish(.failure(.cancelled))
            }
        } catch let error as YouTubeError {
            throw error
        } catch {
            throw .cancelled
        }
    }

    private func finish(_ result: Result<String, YouTubeError>) {
        let continuation = box.withLock { state -> CheckedContinuation<String, any Error>? in
            guard state.result == nil else { return nil }
            state.result = result
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume(with: result.mapError { $0 as any Error })
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            guard let self else { return connection.cancel() }
            var buffer = buffer
            if let data { buffer.append(data) }
            if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                self.respond(connection, request: buffer)
            } else if complete || error != nil || buffer.count > 65_536 {
                connection.cancel()
            } else {
                self.read(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, request: Data) {
        let line = String(decoding: request.prefix { $0 != 0x0D }, as: UTF8.self)
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET",
              let components = URLComponents(string: String(parts[1])), components.path == path else {
            return reply(connection, status: "404 Not Found", text: "Not found.", then: nil)
        }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        let code = value("code"), oauthError = value("error")
        guard code != nil || oauthError != nil else {
            return reply(connection, status: "404 Not Found", text: "Not found.", then: nil)
        }
        // Not our redirect (a stale tab, another local program): refuse it and keep waiting for the real one.
        guard value("state") == expectedState else {
            return reply(connection, status: "400 Bad Request", text: "Unexpected sign-in response.", then: nil)
        }
        let result: Result<String, YouTubeError>
        if let oauthError {
            result = .failure(oauthError == "access_denied" ? .reconnectRequired : .badResponse("sign-in was not completed"))
        } else if let code, !code.isEmpty {
            result = .success(code)
        } else {
            result = .failure(.badResponse("empty authorization code"))
        }
        let ok = if case .success = result { true } else { false }
        reply(connection, status: "200 OK",
              text: ok ? "EditDay is connected. You can close this tab." : "The sign-in did not finish. You can close this tab and return to EditDay.") { [weak self] in
            self?.finish(result)
        }
    }

    private func reply(_ connection: NWConnection, status: String, text: String, then: (@Sendable () -> Void)?) {
        let body = "<!doctype html><meta charset=\"utf-8\"><title>EditDay</title><p>\(text)</p>"
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + body).utf8), contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in
            then?()
            self.queue.asyncAfter(deadline: .now() + 1) { connection.cancel() }
        })
    }
}
