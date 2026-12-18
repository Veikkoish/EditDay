import EditDayCore
import EditDayServices
import Foundation

/// Progress of an Instagram or TikTok upload.
public enum SocialProgress: Sendable, Equatable {
    /// Share of the file handed to the network, 0...1.
    case uploading(Double)
    case processing
    /// Something the user should read while the upload continues.
    case notice(String)
}

/// Pieces shared by the Instagram and TikTok publishers.
enum SocialSupport {
    /// A per-project sidecar next to `project.json`. An unreadable file is never treated as "nothing posted".
    static func loadSidecar<T: Codable>(_ type: T.Type, name: String, projectDir: URL, empty: @autoclosure () -> T)
        throws(PublishError) -> T {
        let url = projectDir.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return empty() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url), let value = try? decoder.decode(T.self, from: data) else {
            throw .invalid("cannot read \(url.path); fix or remove it (it records what was already posted)")
        }
        return value
    }

    /// Caller must hold `PublishLock`.
    static func saveSidecar<T: Codable>(_ value: T, name: String, projectDir: URL) throws(PublishError) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let url = projectDir.appendingPathComponent(name)
        guard let data = try? encoder.encode(value), (try? PrivateFile.write(data, to: url)) != nil else {
            throw .invalid("cannot write \(url.path)")
        }
    }

    static func sessionFile(paths: EditDayPaths, folder: String, projectId: String) -> URL {
        let safe = String(projectId.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" })
        return paths.secretsDir.appendingPathComponent(folder, isDirectory: true).appendingPathComponent("\(safe).json")
    }

    static func deleteSessions(paths: EditDayPaths, folder: String) {
        try? FileManager.default.removeItem(at: paths.secretsDir.appendingPathComponent(folder, isDirectory: true))
    }

    static func map(_ error: SocialError, service: String) -> PublishError {
        switch error {
        case .reconnect: .socialReconnect("Reconnect \(service): the sign-in expired or was revoked.")
        case .setup(let m), .invalid(let m), .io(let m): .invalid(m)
        case .inFlight: .inProgress
        case .cancelled: .cancelled
        case .remote, .network, .unknownOutcome: .remote("\(service): \(error.message)")
        }
    }

    static func stamp(_ handle: FileHandle) throws(PublishError) -> FileStamp {
        do { return try FileStamp(handle: handle) } catch { throw .invalid(error.message) }
    }

    static func verify(_ stamp: FileStamp, handle: FileHandle, path: String) throws(PublishError) {
        do { try stamp.verify(handle: handle, path: path) } catch { throw .invalid(error.message) }
    }

    static func fingerprint(_ handle: FileHandle, path: String) async throws(PublishError) -> RenderFingerprint {
        let task = Task.detached { () -> Result<RenderFingerprint, PublishError> in
            do throws(PublishError) { return .success(try RenderSource.fingerprint(handle, path: path)) } catch { return .failure(error) }
        }
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        return try result.get()
    }

    static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Opens the sign-in page and waits for the authorization code on a loopback listener.
    static func signIn(
        service: String, state: String, port: UInt16 = 0, path: String, redirectHost: String, timeout: Duration,
        url: @Sendable (_ redirectURI: String) throws(SocialError) -> URL, openBrowser: @Sendable (URL) -> Void
    ) async throws(PublishError) -> (code: String, redirectURI: String) {
        let receiver: LoopbackReceiver
        do {
            receiver = try LoopbackReceiver(state: state, port: port, path: path, redirectHost: redirectHost, serviceName: service)
            try await receiver.start()
        } catch { throw map(error, service: service) }
        defer { receiver.cancel() }
        let redirect = receiver.redirectURI
        do { openBrowser(try url(redirect)) } catch { throw map(error, service: service) }
        do { return (try await receiver.waitForCode(timeout: timeout), redirect) } catch { throw map(error, service: service) }
    }

    private static func map(_ error: YouTubeError, service: String) -> PublishError {
        switch error {
        case .reconnectRequired: .invalid("\(service) sign-in was not approved. Try connecting again.")
        case .timedOut: .invalid("\(service) sign-in timed out. Try connecting again.")
        case .cancelled: .cancelled
        case .io(let m): .invalid(m)
        default: .invalid("\(service) sign-in was not completed. Try connecting again.")
        }
    }

    static func ledger(paths: EditDayPaths, projectId: String, service: String, operation: String) {
        if let config = try? Config.load(paths: paths), let pricing = try? Pricing.bundled() {
            try? UsageLedger(paths: paths, config: config, pricing: pricing).record(UsageEntry(
                project: projectId, service: service, operation: operation, units: 1, unit: "video", estCostUSD: 0))
        }
    }
}
