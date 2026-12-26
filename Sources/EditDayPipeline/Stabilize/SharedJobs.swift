import Foundation

/// Long work on a file that several places may ask for at once (preview, export, a second window). It runs once, and stops
/// when the last one waiting for it gives up. Whoever gives up is let go at once; whoever asks later gets a fresh job.
actor SharedJobs<Value: Sendable, Failure: Error> {
    private struct Waiter {
        let answer: CheckedContinuation<Result<Value, Failure>, Never>
        let progress: (@Sendable (Double) -> Void)?
        let cancelled: Failure
    }
    private struct Job {
        let id = UUID()
        var waiting: [UUID: Waiter] = [:]
        var task: Task<Void, Never>?
    }
    private var jobs: [URL: Job] = [:]

    /// `cancelled` is thrown to a caller whose own task is cancelled.
    func run(_ url: URL, cancelled: Failure, progress: (@Sendable (Double) -> Void)?,
             _ work: @escaping @Sendable (@escaping @Sendable (Double) -> Void) async -> Result<Value, Failure>) async throws(Failure) -> Value {
        let id = UUID(), key = url.standardizedFileURL
        if jobs[key] == nil {
            var job = Job()
            let number = job.id
            job.task = Task {
                let result = await work { done in Task { await self.report(key, number, done) } }
                self.finish(key, number, result)
            }
            jobs[key] = job
        }
        // `leave` runs on this actor too, so it comes after the waiter is in the list.
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { jobs[key]?.waiting[id] = Waiter(answer: $0, progress: progress, cancelled: cancelled) }
        } onCancel: { Task { await self.leave(key, id) } }
        return try result.get()
    }

    private func report(_ key: URL, _ number: UUID, _ done: Double) {
        guard let job = jobs[key], job.id == number else { return }
        for waiter in job.waiting.values { waiter.progress?(done) }
    }

    private func finish(_ key: URL, _ number: UUID, _ result: Result<Value, Failure>) {
        guard let job = jobs[key], job.id == number else { return }
        jobs[key] = nil
        for waiter in job.waiting.values { waiter.answer.resume(returning: result) }
    }

    private func leave(_ key: URL, _ id: UUID) {
        guard let waiter = jobs[key]?.waiting.removeValue(forKey: id) else { return }
        waiter.answer.resume(returning: .failure(waiter.cancelled))
        guard jobs[key]?.waiting.isEmpty == true else { return }
        jobs.removeValue(forKey: key)?.task?.cancel()
    }
}
