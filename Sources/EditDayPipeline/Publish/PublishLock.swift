import Darwin
import Foundation

/// Non-blocking cross-process lock on `<project>/publish.lock`. Separate from the store's `.lock`.
final class PublishLock: Sendable {
    static let fileName = "publish.lock"
    private let fd: Int32

    private init(fd: Int32) { self.fd = fd }

    static func acquire(projectDir: URL) throws(PublishError) -> PublishLock {
        let path = projectDir.appendingPathComponent(fileName).path
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw .invalid("cannot open \(path): \(String(cString: strerror(errno)))") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            if code == EWOULDBLOCK { throw .inProgress }
            throw .invalid("cannot lock \(path): \(String(cString: strerror(code)))")
        }
        return PublishLock(fd: fd)
    }

    /// Throws `.inProgress` while an upload of this project holds the lock. Creates nothing.
    static func ensureFree(projectDir: URL) throws(PublishError) {
        guard FileManager.default.fileExists(atPath: projectDir.appendingPathComponent(fileName).path) else { return }
        _ = try acquire(projectDir: projectDir)
    }

    deinit {
        flock(fd, LOCK_UN)
        close(fd)
    }
}
