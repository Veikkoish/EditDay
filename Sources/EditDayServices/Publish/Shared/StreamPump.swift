import Darwin
import Foundation
import Synchronization

/// Feeds a byte range of a file into one end of a bound stream pair, in reads of at most 1 MiB.
///
/// `@unchecked Sendable`: `output` and the descriptor are only touched on `queue` after `start`; `input` is handed
/// out once before `start`; the rest is behind a `Mutex`.
final class StreamPump: @unchecked Sendable {
    private struct State {
        var cancelled = false
        var failure: SocialError?
    }

    private var input: InputStream?
    private let output: OutputStream
    private let fd: Int32
    private let offset: Int64
    private let length: Int64
    private let progress: @Sendable (Int64) -> Void
    private let queue = DispatchQueue(label: "editday.publish.stream-pump")
    private let state = Mutex(State())
    private let started = Mutex(false)

    init?(file: FileHandle, offset: Int64, length: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        var input: InputStream?
        var output: OutputStream?
        Stream.getBoundStreams(withBufferSize: 256 << 10, inputStream: &input, outputStream: &output)
        guard let input, let output else { return nil }
        // A duplicate descriptor read with pread: same open file as the stamped handle, no shared seek position.
        let fd = fcntl(file.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard fd >= 0 else { return nil }
        self.input = input; self.output = output; self.fd = fd
        self.offset = offset; self.length = length; self.progress = progress
    }

    deinit {
        if !started.withLock({ $0 }) { Darwin.close(fd) }
    }

    var failure: SocialError? { state.withLock { $0.failure } }

    func takeInput() -> InputStream? {
        defer { input = nil }
        return input
    }

    func cancel() { state.withLock { $0.cancelled = true } }

    /// `onFailure` runs when the file can't supply the promised bytes, so the request can be aborted.
    func start(onFailure: @escaping @Sendable () -> Void) {
        started.withLock { $0 = true }
        queue.async {
            self.output.open()
            let failure = self.run()
            if let failure {
                self.state.withLock { $0.failure = failure }
                onFailure()
            }
            self.output.close()
            Darwin.close(self.fd)
        }
    }

    private var stopped: Bool { state.withLock { $0.cancelled } }

    private func run() -> SocialError? {
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var position = offset
        let end = offset + length
        while position < end {
            if stopped { return nil }
            let want = Int(min(Int64(buffer.count), end - position))
            let count = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, want, off_t(position)) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return .io("the render file changed while uploading") }
            var sent = 0
            while sent < count {
                if stopped { return nil }
                switch output.streamStatus {
                case .error, .closed: return nil
                default: break
                }
                // Never block in `write`: a reader that went away would leave this queue stuck.
                guard output.hasSpaceAvailable else { usleep(2000); continue }
                let written = buffer.withUnsafeBufferPointer { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return output.write(base + sent, maxLength: count - sent)
                }
                if written < 0 { return nil }
                sent += written
            }
            position += Int64(count)
            progress(position - offset)
        }
        return nil
    }
}
