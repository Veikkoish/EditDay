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
/// on a private concurrent dispatch queue, outside Swift's cooperative pool. Blocking a cooperative thread while
/// AVFoundation's own threads wait for work can park every pool thread and deadlock the process (seen with many
/// parallel tests). Task cancellation sets the `CancelFlag` passed to `body`, which the loop must poll.
enum BlockingIO {
    private static let queue = DispatchQueue(label: "editday.media.blocking-io", qos: .userInitiated,
                                             attributes: .concurrent)

    static func run<T: Sendable, E: Error>(_ body: @escaping @Sendable (CancelFlag) throws(E) -> T)
        async throws(E) -> T
    {
        let flag = CancelFlag()
        let result: Result<T, E> = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Result<T, E>, Never>) in
                queue.async {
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
