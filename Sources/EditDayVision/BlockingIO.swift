import Foundation

/// Runs synchronous Vision work (`VNImageRequestHandler.perform`) on a private queue, a few at a time, outside
/// Swift's cooperative pool, so many parallel OCR stripes can't park every pool thread. (Mirror of the internal
/// helper in EditDayMedia; Vision does not depend on Media.) Each body is a single bounded request, so there is no
/// loop to cancel: the caller checks `Task.isCancelled` between frames.
enum BlockingIO {
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "editday.vision.blocking-io"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 8
        return queue
    }()

    static func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { (c: CheckedContinuation<T, Never>) in
            queue.addOperation { c.resume(returning: body()) }
        }
    }
}
