import Foundation
import Synchronization

/// Cancellation flag shared between an async caller and a blocking loop running on `BlockingIO`'s queue.
/// (`Task.isCancelled` is always false there: GCD threads have no current task.)
final class CancelFlag: Sendable {
    private let flag = Atomic<Bool>(false)
    var isCancelled: Bool { flag.load(ordering: .acquiring) }
    func cancel() { flag.store(true, ordering: .releasing) }
}

/// Runs synchronous, blocking AVFoundation/Vision work (`copyNextSampleBuffer` loops, `VNImageRequestHandler.perform`)
/// on a private queue, a few at a time, outside Swift's cooperative pool. Blocking a cooperative thread while
/// AVFoundation's own threads wait for work can park every pool thread and deadlock the process (seen with many
/// parallel tests), and so can blocking most of the 64 threads the system hands out to all queues together: 40 reads at once
/// finished, 50 never did. Hence the limit here and in the helpers like this one in Vision (8) and Pipeline (8). A body must
/// not wait for another one. Task cancellation sets the `CancelFlag` passed to `body`, which the loop must poll.
enum BlockingIO {
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "editday.media.blocking-io"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 12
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

/// Hands a non-Sendable AVFoundation object to a `BlockingIO` body.
///
/// `@unchecked Sendable` justification: the wrapped value is only touched inside the `BlockingIO.run` body while the
/// caller is suspended awaiting that same body, so there is never concurrent access from two isolation domains.
struct BlockingTransfer<Value>: @unchecked Sendable {
    let value: Value
}
