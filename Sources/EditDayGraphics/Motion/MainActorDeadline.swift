import Foundation

/// Runs one main-actor WebKit step with a deadline, without blocking any thread.
///
/// WebKit completions (navigation, `callAsyncJavaScript`, `takeSnapshot`) ignore task cancellation, and a page whose
/// `render(t)` promise never settles — or a hung or crashed WebContent process — would otherwise await forever.
/// The step and a timer race; the first to finish resumes the caller exactly once, the loser is cancelled and its
/// late result dropped. `onTimeout` runs before the caller resumes (the capture kills its WebContent process, so the
/// abandoned WebKit completion fires with an error and nothing lingers). Task cancellation resumes with `.cancelled`.
@MainActor
enum MainActorDeadline {
    /// Resumes the waiting caller once. A result that arrives before the continuation is attached is kept.
    @MainActor
    private final class Gate<T: Sendable> {
        private var continuation: CheckedContinuation<Result<T, MotionError>, Never>?
        private var early: Result<T, MotionError>?
        private var done = false
        var tasks: [Task<Void, Never>] = []

        func attach(_ c: CheckedContinuation<Result<T, MotionError>, Never>) {
            if let early { c.resume(returning: early) } else { continuation = c }
        }

        func resume(_ result: Result<T, MotionError>) {
            guard !done else { return }
            done = true
            tasks.forEach { $0.cancel() }
            if let c = continuation {
                continuation = nil
                c.resume(returning: result)
            } else {
                early = result
            }
        }
    }

    static func run<T: Sendable>(_ timeout: Duration, frame: Int, onTimeout: @escaping @MainActor () -> Void,
                       _ body: @escaping @MainActor () async throws(MotionError) -> T) async throws(MotionError) -> T
    {
        if Task.isCancelled { throw .cancelled }
        let gate = Gate<T>()
        let work = Task { @MainActor in
            let r: Result<T, MotionError>
            do throws(MotionError) { r = .success(try await body()) } catch { r = .failure(error) }
            gate.resume(r)
        }
        let timer = Task { @MainActor in
            do { try await Task.sleep(for: timeout) } catch { return }
            onTimeout()
            gate.resume(.failure(.timeout(frame: frame)))
        }
        gate.tasks = [work, timer]
        let result: Result<T, MotionError> = await withTaskCancellationHandler {
            await withCheckedContinuation { gate.attach($0) }
        } onCancel: {
            Task { @MainActor in gate.resume(.failure(.cancelled)) }
        }
        return try result.get()
    }
}
