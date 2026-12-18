import Darwin
import Foundation

/// Cross-process lock on `<project>/publish.lock` (`flock`, atomic; the kernel drops it when the holder dies).
/// Separate from the store's `.lock`.
///
/// Holders are either `.long` (an upload or a final render: minutes) or `.brief` (a draft save: milliseconds).
/// After locking, the holder writes `"<kind> <pid>"` into the file and clears it again before unlocking. That
/// owner line lets an async acquirer (`acquireWaiting`) tell the two apart: a live `.long` holder is refused at
/// once with `.inProgress` (two publishers: exactly one proceeds), while a brief holder, an unwritten line or a
/// dead owner's leftover is waited out up to a bounded timeout. Without that, a caption draft save landing just
/// before an upload made the upload fail once with "in progress".
final class PublishLock: Sendable {
    enum Kind: String, Sendable { case long, brief }

    static let fileName = "publish.lock"
    /// How long an upload waits for a brief holder before refusing.
    static let defaultWait: Duration = .seconds(3)
    private let fd: Int32

    private init(fd: Int32) { self.fd = fd }

    static func path(_ projectDir: URL) -> String { projectDir.appendingPathComponent(fileName).path }

    /// One non-blocking attempt. Throws `.inProgress` if anyone holds the lock.
    static func acquire(projectDir: URL, kind: Kind = .long) throws(PublishError) -> PublishLock {
        guard let lock = try attempt(projectDir: projectDir, kind: kind) else { throw .inProgress }
        return lock
    }

    /// Takes the lock, waiting up to `timeout` while it is held by a brief or unknown holder; a live `.long` holder
    /// (another upload or a render) is refused at once. Throws `.inProgress` on refusal or timeout.
    static func acquireWaiting(projectDir: URL, kind: Kind = .long,
                               timeout: Duration = defaultWait) async throws(PublishError) -> PublishLock {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            if let lock = try attempt(projectDir: projectDir, kind: kind) { return lock }
            if holderIsLiveLong(projectDir: projectDir) || clock.now >= deadline { throw .inProgress }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { throw .cancelled }
        }
    }

    /// Throws `.inProgress` while an upload of this project holds the lock. Creates nothing.
    static func ensureFree(projectDir: URL) throws(PublishError) {
        guard FileManager.default.fileExists(atPath: path(projectDir)) else { return }
        _ = try acquire(projectDir: projectDir, kind: .brief)
    }

    /// The lock, or nil when someone else holds it.
    private static func attempt(projectDir: URL, kind: Kind) throws(PublishError) -> PublishLock? {
        let path = path(projectDir)
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw .invalid("cannot open \(path): \(String(cString: strerror(errno)))") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            if code == EWOULDBLOCK || code == EINTR { return nil }
            throw .invalid("cannot lock \(path): \(String(cString: strerror(code)))")
        }
        let owner = Array("\(kind.rawValue) \(getpid())\n".utf8)
        _ = ftruncate(fd, 0)
        _ = owner.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) }
        return PublishLock(fd: fd)
    }

    /// True when the owner line names a `.long` holder whose process is alive.
    static func holderIsLiveLong(projectDir: URL) -> Bool {
        guard let data = FileManager.default.contents(atPath: path(projectDir)) else { return false }
        let parts = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace)
        guard parts.count == 2, parts[0] == Kind.long.rawValue, let pid = pid_t(parts[1]) else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    deinit {
        _ = ftruncate(fd, 0)
        flock(fd, LOCK_UN)
        close(fd)
    }
}
