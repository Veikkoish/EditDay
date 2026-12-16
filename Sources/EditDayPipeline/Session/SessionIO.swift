import Foundation

/// Runs synchronous file I/O (`ProjectStore`, which polls its lock with `Thread.sleep`) on a private serial
/// dispatch queue, outside Swift's cooperative pool, so blocking never parks a pool thread. Serial: one session's
/// reads and writes happen in submission order. (Same pattern as `EditDayMedia.BlockingIO`.)
final class SessionIO: Sendable {
    private let queue: DispatchQueue

    init(label: String = "editday.session.io") {
        queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    func run<T: Sendable, E: Error>(_ body: @escaping @Sendable () throws(E) -> T) async throws(E) -> T {
        let result: Result<T, E> = await withCheckedContinuation { (c: CheckedContinuation<Result<T, E>, Never>) in
            queue.async {
                c.resume(returning: Result { () throws(E) -> T in try body() })
            }
        }
        return try result.get()
    }
}
