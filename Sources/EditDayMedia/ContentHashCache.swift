import CryptoKit
import Darwin
import Foundation

/// A disposable cache of streamed hashes. A failed cache read or write never prevents hashing.
public struct ContentHashCache: Sendable {
    private let directory: URL

    public init(directory: URL) { self.directory = directory }

    struct Fingerprint: Codable, Equatable, Sendable {
        var path: String
        var device: UInt64
        var inode: UInt64
        var size: Int64
        var modifiedSeconds: Int64
        var modifiedNanos: Int64
        var changedSeconds: Int64
        var changedNanos: Int64
    }

    private struct Entry: Codable {
        var fingerprint: Fingerprint
        var hash: String
    }

    static func fingerprint(_ url: URL) -> Fingerprint? {
        var info = stat()
        guard fstatat(AT_FDCWD, url.path, &info, 0) == 0,
              (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Fingerprint(path: url.path, device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(info.st_ino),
                           size: Int64(info.st_size), modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
                           modifiedNanos: Int64(info.st_mtimespec.tv_nsec),
                           changedSeconds: Int64(info.st_ctimespec.tv_sec),
                           changedNanos: Int64(info.st_ctimespec.tv_nsec))
    }

    /// Identity of a local file generation, without reading its contents. Atomic replacement changes it.
    public static func fileIdentity(_ url: URL) -> String? {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        guard let fingerprint = fingerprint(canonical) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(fingerprint) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// `progress` receives 0…1 while the file is read; a cached hash reports nothing.
    public func sha256(_ url: URL, progress: ((Double) -> Void)? = nil) throws(MediaError) -> String {
        try sha256(url, hashFile: { (file) throws(MediaError) in try ContentHasher.sha256(file, progress: progress) })
    }

    // Injectable hashing lets tests observe hits and mutations without timing assumptions.
    func sha256(_ url: URL, hashFile: (URL) throws(MediaError) -> String) throws(MediaError) -> String {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        guard let before = Self.fingerprint(canonical) else { return try hashFile(canonical) }
        let key = SHA256.hash(data: Data(before.path.utf8)).map { String(format: "%02x", $0) }.joined()
        let entryURL = directory.appendingPathComponent(key + ".json")
        if let data = try? Data(contentsOf: entryURL),
           let entry = try? JSONDecoder().decode(Entry.self, from: data),
           entry.fingerprint == before, Self.validHash(entry.hash),
           Self.fingerprint(canonical) == before {
            return entry.hash
        }
        let hash = try hashFile(canonical)
        // Do not cache a hash if the file changed or was replaced while being read.
        guard Self.fingerprint(canonical) == before else {
            throw .io(path: canonical.path, message: "File changed while hashing.")
        }
        if let data = try? JSONEncoder().encode(Entry(fingerprint: before, hash: hash)) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: entryURL, options: .atomic)
            } catch { /* Cache storage is optional. */ }
        }
        return hash
    }

    private static func validHash(_ hash: String) -> Bool {
        hash.hasPrefix("sha256:") && hash.utf8.count == 71 &&
            hash.dropFirst(7).utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
