import Darwin
import Foundation
import Synchronization

/// Cross-process exclusive lock on a persistent file via `flock(2)`.
///
/// The lock file is created once and never unlinked; the kernel drops the lock when the holder's
/// descriptor closes (including on process death), so there is no stale-lock takeover.
/// flock locks belong to the open file description, so two descriptors in one process already
/// conflict; an in-process registry (keyed by device + inode) additionally guarantees that two
/// holders in this process can never both own the same lock file.
/// After acquiring, the holder writes its pid into the file for diagnostics only.
struct FileLock: Sendable {
    let url: URL
    private let fd: Int32
    private let key: Key
    private let token: UInt64

    struct Key: Hashable, Sendable {
        var device: UInt64
        var inode: UInt64
    }

    private static let held = Mutex<(owners: [Key: UInt64], last: UInt64)>(([:], 0))

    static func acquire(
        at url: URL, timeout: TimeInterval, pollInterval: TimeInterval = 0.01
    ) throws(StoreError) -> FileLock {
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw .io(path: url.path, message: String(cString: strerror(errno))) }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            let message = String(cString: strerror(errno))
            close(fd)
            throw .io(path: url.path, message: message)
        }
        let key = Key(device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino))
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let token: UInt64? = held.withLock {
                guard $0.owners[key] == nil else { return nil }
                $0.last += 1
                $0.owners[key] = $0.last
                return $0.last
            }
            if let token {
                if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                    writeHolder(fd)
                    return FileLock(url: url, fd: fd, key: key, token: token)
                }
                let code = errno
                held.withLock { $0.owners[key] = nil }
                if code != EWOULDBLOCK && code != EINTR {
                    close(fd)
                    throw .io(path: url.path, message: "flock: \(String(cString: strerror(code)))")
                }
            }
            if Date() >= deadline {
                let holder = readHolderPID(url)
                close(fd)
                throw .locked(holderPID: holder)
            }
            Thread.sleep(forTimeInterval: pollInterval)
        }
    }

    /// Unlocks and closes. Call exactly once.
    func release() {
        flock(fd, LOCK_UN)
        close(fd)
        Self.held.withLock { $0.owners[key] = nil }
    }

    /// True until `release()`. False too when the lock file was replaced, since another process could then lock the new one.
    var isHeld: Bool {
        var info = stat()
        guard stat(url.path, &info) == 0,
              key == Key(device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino)) else { return false }
        return Self.held.withLock { $0.owners[key] == token }
    }

    private static func writeHolder(_ fd: Int32) {
        let bytes = Array("\(getpid())\n".utf8)
        ftruncate(fd, 0)
        _ = bytes.withUnsafeBufferPointer { buffer -> Int in
            guard let base = buffer.baseAddress else { return 0 }
            return pwrite(fd, base, buffer.count, 0)
        }
    }

    /// Diagnostic pid from the lock file; nil if absent or unparsable.
    static func readHolderPID(_ url: URL) -> Int32? {
        guard let data = FileManager.default.contents(atPath: url.path) else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return Int32(text)
    }
}
