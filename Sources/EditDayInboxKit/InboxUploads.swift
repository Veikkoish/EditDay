import Foundation
import Synchronization

/// Sends parts from files, so iOS can go on while the app is not running. Tests use an ordinary session.
public final class InboxUploads: NSObject, URLSessionDataDelegate {
    public struct Part: Hashable, Sendable {
        public var job: String
        public var number: Int
        /// Not a part: the question whether the server has the whole file.
        static let finish = -1
        /// The same question asked later, only to learn whether the server is back.
        static let knock = -2
    }

    /// One try to send a part. Each has a file of its own: the end of an old try must not take away the file of the new one.
    public struct Try: Hashable, Sendable {
        public var part: Part
        var tag: String
        /// Handed over while the app slept. iOS sends those when it suits it, hours later perhaps, also once the app is open again.
        var late: Bool { tag.hasPrefix("l") }

        init(_ part: Part, late: Bool = false) { self.part = part; tag = (late ? "l" : "n") + String(UInt32.random(in: .min ... .max), radix: 16) }
        /// Survives the app in the background session.
        var note: String { "\(part.job)/\(part.number)/\(tag)" }
        init?(note: String?) {
            guard let words = note?.split(separator: "/"), words.count == 3, let number = Int(words[1]) else { return nil }
            part = Part(job: String(words[0]), number: number); tag = String(words[2])
        }
    }

    private struct State {
        var session: URLSession?
        var answers: [Int: Data] = [:]
        var ended: (@Sendable (Try, InboxError?) async -> Void)?
        var allDone: (@Sendable () -> Void)?
        /// Whether iOS sends for the app while it sleeps, also at a later time.
        var background = false
        /// Ends being handled; the system may put the app to sleep only after them.
        var handling = 0
        var quiet = false
    }
    private let state = Mutex(State())

    /// `ended` is told about every part, also those that ended while the app was not running.
    public func start(_ configuration: URLSessionConfiguration, ended: @escaping @Sendable (Try, InboxError?) async -> Void) {
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        // Many parts share one line, and the server reads a whole file again before it says that it has it.
        configuration.timeoutIntervalForRequest = 900
        configuration.httpMaximumConnectionsPerHost = 4
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let background = configuration.identifier != nil
        state.withLock { $0.ended = ended; $0.session = session; $0.background = background }
    }

    /// Called once when everything the system woke the app for is handled.
    public func whenQuiet(_ done: @escaping @Sendable () -> Void) {
        state.withLock { $0.allDone = done }
        settle()
    }

    var worksAsleep: Bool { state.withLock { $0.background } }

    func tries() async -> Set<Try> {
        guard let session = state.withLock({ $0.session }) else { return [] }
        return Set(await session.allTasks.filter { $0.state == .running || $0.state == .suspended }.compactMap { Try(note: $0.taskDescription) })
    }

    func inFlight() async -> Set<Part> { Set(await tries().map(\.part)) }

    func send(_ request: URLRequest, file: URL, as one: Try, after: Double? = nil) {
        // Inside the lock: a session that was ended meanwhile must not get a task, that ends the app.
        guard let task = state.withLock({ $0.session?.uploadTask(with: request, fromFile: file) }) else { return }
        task.taskDescription = one.note
        if let after { task.earliestBeginDate = Date(timeIntervalSinceNow: after) }
        task.resume()
    }

    func cancel(where wanted: (Try) -> Bool) async {
        for task in await state.withLock({ $0.session })?.allTasks ?? [] { if let one = Try(note: task.taskDescription), wanted(one) { task.cancel() } }
    }

    func cancel(job: String) async { await cancel { $0.part.job == job } }

    public func invalidate() {
        state.withLock { state in state.session?.invalidateAndCancel(); state.session = nil }
    }

    // MARK: - The session's answers

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        state.withLock { state in
            // Answers are a few words; more is nonsense.
            if (state.answers[dataTask.taskIdentifier]?.count ?? 0) + data.count <= 4096 { state.answers[dataTask.taskIdentifier, default: Data()] += data }
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? { nil }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (answer, ended) = state.withLock { state in
            state.handling += 1
            state.quiet = false
            return (state.answers.removeValue(forKey: task.taskIdentifier) ?? Data(), state.ended)
        }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let problem: InboxError? = if let error { InboxClient.describe(error) } else if status == 200 { nil } else {
            InboxError.from(status: status ?? 0, body: answer)
        }
        let one = Try(note: task.taskDescription)
        Task {
            if let one { await ended?(one, problem) }
            state.withLock { $0.handling -= 1 }
            settle()
        }
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        state.withLock { $0.quiet = true }
        settle()
    }

    private func settle() {
        let done = state.withLock { state -> (@Sendable () -> Void)? in
            guard state.quiet, state.handling == 0, let done = state.allDone else { return nil }
            // The next time the system wakes the app starts from the beginning.
            state.allDone = nil; state.quiet = false
            return done
        }
        done?()
    }
}
