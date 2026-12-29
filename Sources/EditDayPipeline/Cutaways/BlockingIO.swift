import Foundation
import Synchronization

/// Cancellation flag for a blocking body (`Task.isCancelled` is always false on GCD threads).
final class CancelFlag: Sendable {
    private let flag = Atomic<Bool>(false)
    var isCancelled: Bool { flag.load(ordering: .acquiring) }
    func cancel() { flag.store(true, ordering: .releasing) }
}

/// Runs synchronous file work and sound reading on a private queue, outside Swift's cooperative pool (the Pipeline
/// counterpart of `EditDayMedia`'s `BlockingIO`, which says why only a few at a time). A body must not wait for another
/// one. Task cancellation sets the flag passed to `body`.
enum BlockingIO {
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "editday.pipeline.blocking-io"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 8
        return queue
    }()

    static func run<T: Sendable, E: Error>(_ body: @escaping @Sendable (CancelFlag) throws(E) -> T)
        async throws(E) -> T
    {
        let flag = CancelFlag()
        let result: Result<T, E> = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Result<T, E>, Never>) in
                queue.addOperation {
                    c.resume(returning: Result { () throws(E) -> T in try body(flag) })
                }
            }
        } onCancel: {
            flag.cancel()
        }
        return try result.get()
    }
}
