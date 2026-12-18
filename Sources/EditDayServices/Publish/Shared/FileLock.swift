import Darwin
import Foundation

/// Exclusive cross-process `flock` that waits for the holder, up to a timeout.
public final class FileLock: Sendable {
    private let fd: Int32

    private init(fd: Int32) { self.fd = fd }

    public static func acquire(at url: URL, timeout: Duration = .seconds(30)) async throws(SocialError) -> FileLock {
        let dir = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw .io("cannot open \(url.path): \(String(cString: strerror(errno)))") }
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else {
                close(fd)
                throw .io("cannot lock \(url.path): \(String(cString: strerror(code)))")
            }
            guard clock.now < deadline else {
                close(fd)
                throw .inFlight
            }
            do { try await Task.sleep(for: .milliseconds(50)) } catch {
                close(fd)
                throw .cancelled
            }
        }
        return FileLock(fd: fd)
    }

    deinit {
        flock(fd, LOCK_UN)
        close(fd)
    }
}
