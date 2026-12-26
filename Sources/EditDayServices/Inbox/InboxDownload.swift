import EditDayInboxKit
import Foundation
import Synchronization

/// Fetches one file from the server straight to disk, and goes on where an earlier try stopped.
public enum InboxDownload {
    /// `file` is complete and has the right hash when this returns; otherwise what came is kept beside it for the next try.
    public static func run(_ item: InboxItem, client: InboxClient, to file: URL,
                           progress: (@Sendable (Double) -> Void)? = nil) async throws(InboxError) {
        let partial = file.appendingPathExtension("part")
        do { try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true) } catch {
            throw .file("Cannot write to \(file.deletingLastPathComponent().path).")
        }
        if FileManager.default.fileExists(atPath: file.path) {
            if try await hash(file) == item.sha256 { return }
            try? FileManager.default.removeItem(at: file)
        }
        var have = InboxFile.size(partial) ?? 0
        if have > item.size { try? FileManager.default.removeItem(at: partial); have = 0 }
        if have < item.size {
            let free = try? partial.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage
            // The project gets its own copy, so there must be room for two, and some to work with.
            if let free, free < Int64(item.size - have) + Int64(item.size) + 1 << 30 { throw .file("There is not enough free disk space on this Mac.") }
            try await fetch(item, client: client, to: partial, from: have, progress: progress)
        }
        guard InboxFile.size(partial) == item.size, try await hash(partial) == item.sha256 else {
            try? FileManager.default.removeItem(at: partial)
            throw .wrongBytes
        }
        do { try FileManager.default.moveItem(at: partial, to: file) } catch { throw .file("Cannot write \(file.path).") }
    }

    private static func hash(_ file: URL) async throws(InboxError) -> String {
        let result = await Task.detached { () -> Result<String, InboxError> in
            do throws(InboxError) { return .success(try InboxFile.sha256(file)) } catch { return .failure(error) }
        }.value
        return try result.get()
    }

    private static func fetch(_ item: InboxItem, client: InboxClient, to partial: URL, from start: Int,
                              progress: (@Sendable (Double) -> Void)?) async throws(InboxError) {
        if !FileManager.default.fileExists(atPath: partial.path) { FileManager.default.createFile(atPath: partial.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: partial), (try? handle.seekToEnd()) != nil else { throw .file("Cannot write \(partial.path).") }
        defer { try? handle.close() }
        var request = try client.request("GET", "v1/items/\(item.id)/file")
        if start > 0 { request.setValue("bytes=\(start)-", forHTTPHeaderField: "Range") }
        request.timeoutInterval = 60
        let writer = Writer(handle: handle, start: start, size: item.size, progress: progress)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration, delegate: writer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { writer.begin($0, task) }
        } onCancel: { task.cancel() }
        try result.get()
    }
}

/// Writes what arrives, in order, on the session's own queue.
private final class Writer: NSObject, URLSessionDataDelegate {
    private struct State {
        var done: CheckedContinuation<Result<Void, InboxError>, Never>?
        var written: Int
        var problem: InboxError?
    }
    private let state: Mutex<State>
    private let handle: FileHandle
    private let start: Int
    private let size: Int
    private let progress: (@Sendable (Double) -> Void)?

    init(handle: FileHandle, start: Int, size: Int, progress: (@Sendable (Double) -> Void)?) {
        self.handle = handle; self.start = start; self.size = size; self.progress = progress
        state = Mutex(State(written: start))
    }

    func begin(_ done: CheckedContinuation<Result<Void, InboxError>, Never>, _ task: URLSessionDataTask) {
        state.withLock { $0.done = done }
        task.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        let http = response as? HTTPURLResponse
        // Asking for the rest and getting the whole file, or another amount, would put bytes in the wrong place.
        if http?.statusCode == (start > 0 ? 206 : 200), http?.expectedContentLength == Int64(size - start) { return .allow }
        let problem: InboxError = switch http?.statusCode {
        case 401: .notPaired
        case 200, 206, nil: .badAnswer
        case let status?: .refused(status: status, word: "")
        }
        state.withLock { $0.problem = problem }
        return .cancel
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do { try handle.write(contentsOf: data) } catch {
            state.withLock { $0.problem = .file("Cannot write to this Mac’s disk.") }
            dataTask.cancel()
            return
        }
        let written = state.withLock { state in state.written += data.count; return state.written }
        progress?(min(1, Double(written) / Double(max(1, size))))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (done, problem) = state.withLock { state in
            defer { state.done = nil }
            return (state.done, state.problem ?? error.map(InboxClient.describe))
        }
        done?.resume(returning: problem.map { .failure($0) } ?? .success(()))
    }
}
