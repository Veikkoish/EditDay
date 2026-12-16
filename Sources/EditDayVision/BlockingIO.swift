import Foundation

/// Runs synchronous Vision work (`VNImageRequestHandler.perform`) on a private concurrent dispatch queue, outside
/// Swift's cooperative pool, so many parallel OCR stripes can't park every pool thread. (Mirror of the internal
/// helper in EditDayMedia; Vision does not depend on Media.) Each body is a single bounded request, so there is no
/// loop to cancel: the caller checks `Task.isCancelled` between frames.
enum BlockingIO {
    private static let queue = DispatchQueue(label: "editday.vision.blocking-io", qos: .userInitiated,
                                             attributes: .concurrent)

    static func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { (c: CheckedContinuation<T, Never>) in
            queue.async { c.resume(returning: body()) }
        }
    }
}
