import Foundation
import Synchronization

/// Sends parts from files, so iOS can go on while the app is not running. Tests use an ordinary session.
public final class InboxUploads: NSObject, URLSessionDataDelegate {
    public struct Part: Hashable, Sendable {
        public var job: String
        public var number: Int
        /// Survives the app in the background session.
        var note: String { "\(job)/\(number)" }

        init(job: String, number: Int) { self.job = job; self.number = number }
        init?(note: String?) {
            guard let words = note?.split(separator: "/"), words.count == 2, let number = Int(words[1]) else { return nil }
            self.init(job: String(words[0]), number: number)
        }
    }

    private struct State {
        var session: URLSession?
        var answers: [Int: Data] = [:]
        var ended: (@Sendable (Part, InboxError?) async -> Void)?
        var allDone: (@Sendable () -> Void)?
        /// Ends being handled; the system may put the app to sleep only after them.
        var handling = 0
        var quiet = false
    }
    private let state = Mutex(State())

    /// `ended` is told about every part, also those that ended while the app was not running.
    public func start(_ configuration: URLSessionConfiguration, ended: @escaping @Sendable (Part, InboxError?) async -> Void) {
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        state.withLock { $0.ended = ended; $0.session = session }
    }

    /// Called once when everything the system woke the app for is handled.
    public func whenQuiet(_ done: @escaping @Sendable () -> Void) {
        state.withLock { $0.allDone = done }
        settle()
    }

    func inFlight() async -> Set<Part> {
        guard let session = state.withLock({ $0.session }) else { return [] }
        return Set(await session.allTasks.filter { $0.state == .running || $0.state == .suspended }.compactMap { Part(note: $0.taskDescription) })
    }

    func send(_ request: URLRequest, file: URL, as part: Part) {
        // Inside the lock: a session that was ended meanwhile must not get a task, that ends the app.
        guard let task = state.withLock({ $0.session?.uploadTask(with: request, fromFile: file) }) else { return }
        task.taskDescription = part.note
        task.resume()
    }

    func cancel(job: String) async {
        for task in await state.withLock({ $0.session })?.allTasks ?? [] where Part(note: task.taskDescription)?.job == job { task.cancel() }
    }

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
        let part = Part(note: task.taskDescription)
        Task {
            if let part { await ended?(part, problem) }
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
