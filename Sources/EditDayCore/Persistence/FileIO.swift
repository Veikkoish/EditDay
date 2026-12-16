import Darwin
import Foundation

/// Small file helpers that map failures to `StoreError`.
enum FileIO {
    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    static func read(_ url: URL) throws(StoreError) -> Data {
        guard exists(url) else { throw .notFound(path: url.path) }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw .io(path: url.path, message: error.localizedDescription)
        }
    }

    static func createDirectory(_ url: URL) throws(StoreError) {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw .io(path: url.path, message: error.localizedDescription)
        }
    }

    /// Marker in temp file names: `.<name>.tmp-<pid>-<uuid>`.
    static let tempMarker = ".tmp-"

    /// Durable atomic write: temp file in the destination directory written via fd and
    /// `F_FULLFSYNC`ed, `rename(2)`d into place, then the directory is fsynced.
    /// With `exclusive`, the rename fails with `EEXIST` instead of replacing (returns false).
    @discardableResult
    static func writeAtomically(_ data: Data, to url: URL, exclusive: Bool = false) throws(StoreError) -> Bool {
        let dir = url.deletingLastPathComponent()
        try createDirectory(dir)
        let temp = dir.appendingPathComponent(".\(url.lastPathComponent)\(tempMarker)\(getpid())-\(UUID().uuidString)")
        try writeDurably(data, to: temp)
        let result = exclusive
            ? renamex_np(temp.path, url.path, UInt32(RENAME_EXCL))
            : rename(temp.path, url.path)
        if result != 0 {
            let code = errno
            unlink(temp.path)
            if exclusive && code == EEXIST { return false }
            throw .io(path: url.path, message: "rename failed: \(String(cString: strerror(code)))")
        }
        syncDirectory(dir)
        return true
    }

    /// Creates `url` exclusively, writes all of `data`, full-fsyncs and closes.
    private static func writeDurably(_ data: Data, to url: URL) throws(StoreError) {
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw .io(path: url.path, message: String(cString: strerror(errno))) }
        var failure: String?
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let n = write(fd, base + offset, buffer.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    failure = String(cString: strerror(errno))
                    return
                }
                offset += n
            }
        }
        // F_FULLFSYNC flushes the drive cache; fall back to fsync where unsupported.
        if failure == nil, fcntl(fd, F_FULLFSYNC) != 0, fsync(fd) != 0 {
            failure = "fsync: \(String(cString: strerror(errno)))"
        }
        close(fd)
        if let failure {
            unlink(url.path)
            throw .io(path: url.path, message: failure)
        }
    }

    /// Best-effort fsync of a directory so a completed rename survives power loss.
    static func syncDirectory(_ dir: URL) {
        let fd = open(dir.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        if fcntl(fd, F_FULLFSYNC) != 0 { fsync(fd) }
        close(fd)
    }

    /// Removes leftover temp files (`.<name>.tmp-*`) in `dir` older than `age` seconds. Best-effort.
    static func sweepTempFiles(in dir: URL, olderThan age: TimeInterval = 60) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for name in names where name.hasPrefix(".") && name.contains(tempMarker) {
            let path = dir.appendingPathComponent(name).path
            guard let modified = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                modified < cutoff
            else { continue }
            unlink(path)
        }
    }

    /// Appends `line` plus a newline, creating the file if needed.
    static func appendLine(_ line: Data, to url: URL) throws(StoreError) {
        try createDirectory(url.deletingLastPathComponent())
        var payload = line
        payload.append(0x0A)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else {
            throw .io(path: url.path, message: String(cString: strerror(errno)))
        }
        defer { close(fd) }
        let written = payload.withUnsafeBytes { buffer -> Int in
            guard let base = buffer.baseAddress else { return 0 }
            return write(fd, base, buffer.count)
        }
        guard written == payload.count else {
            throw .io(path: url.path, message: "short write")
        }
    }
}
