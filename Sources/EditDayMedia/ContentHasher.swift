import CryptoKit
import Foundation

public enum ContentHasher {
    /// Streams the file in 1 MiB chunks; returns `sha256:<lowercase hex>`.
    public static func sha256(_ url: URL) throws(MediaError) -> String { try sha256(url, progress: nil) }

    /// `progress` receives 0…1 as the file is read.
    public static func sha256(_ url: URL, progress: ((Double) -> Void)?) throws(MediaError) -> String {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            let size = Double(max(1, try handle.seekToEnd()))
            try handle.seek(toOffset: 0)
            var read = 0.0
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
                read += Double(chunk.count)
                progress?(min(1, read / size))
            }
            return "sha256:" + hasher.finalize().map { String(format: "%02x", $0) }.joined()
        } catch {
            throw MediaError.io(path: url.path, message: error.localizedDescription)
        }
    }
}
