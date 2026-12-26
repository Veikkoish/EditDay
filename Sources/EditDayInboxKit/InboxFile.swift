import CryptoKit
import Foundation

/// Names, hashes and parts of a file.
public enum InboxFile {
    private static let types: [InboxKind: Set<String>] = [
        .photo: ["heic", "heif", "jpg", "jpeg", "png", "webp", "tif", "tiff", "dng", "gif"],
        .video: ["mov", "mp4", "m4v"],
        .audio: ["m4a", "wav", "mp3", "aac", "aif", "aiff"],
    ]

    /// Nil for anything that is not a photo, video or sound EditDay takes from the phone.
    public static func kind(ofName name: String) -> InboxKind? {
        let end = (name as NSString).pathExtension.lowercased()
        return types.first { $0.value.contains(end) }?.key
    }

    /// `name` as it may be used in a folder: one plain name, never hidden, never a path.
    public static func safeName(_ name: String) -> String {
        let last = name.split(whereSeparator: { $0 == "/" || $0 == "\\" || $0 == ":" }).last.map(String.init) ?? ""
        let plain = String(String.UnicodeScalarView(last.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.illegalCharacters.contains($0) && !CharacterSet.newlines.contains($0)
        }))
        let end = (plain as NSString).pathExtension
        var stem = (plain as NSString).deletingPathExtension.trimmingCharacters(in: .whitespaces)
        while stem.hasPrefix(".") { stem.removeFirst() }
        while stem.utf8.count > 150 { stem.removeLast() }
        if stem.isEmpty { stem = "file" }
        return end.isEmpty || end.utf8.count > 10 ? stem : "\(stem).\(end)"
    }

    /// `progress` receives 0…1.
    public static func sha256(_ url: URL, cancelled: () -> Bool = { false }, progress: ((Double) -> Void)? = nil) throws(InboxError) -> String {
        var hasher = SHA256()
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let size = Double(max(1, try handle.seekToEnd()))
            try handle.seek(toOffset: 0)
            var done = 0.0
            var more = true
            while more {
                if cancelled() { throw InboxError.cancelled }
                try autoreleasepool {
                    guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { more = false; return }
                    hasher.update(data: chunk)
                    done += Double(chunk.count)
                }
                progress?(min(1, done / size))
            }
        } catch let error as InboxError { throw error } catch { throw .file("Cannot read \(url.lastPathComponent): \(error.localizedDescription)") }
        return hex(hasher.finalize())
    }

    public static func hex(_ digest: some Sequence<UInt8>) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    public static func size(_ url: URL) -> Int? {
        // Not `resourceValues`: a URL remembers the size it had before.
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
    }

    public static func partCount(size: Int, partSize: Int) -> Int { partSize > 0 ? max(1, (size + partSize - 1) / partSize) : 0 }

    /// The bytes of one part.
    public static func part(_ number: Int, of url: URL, size: Int, partSize: Int) throws(InboxError) -> Data {
        let start = number * partSize, length = min(partSize, size - start)
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(start))
            guard length > 0, let data = try handle.read(upToCount: length), data.count == length else {
                throw InboxError.file("\(url.lastPathComponent) changed while it was being sent.")
            }
            return data
        } catch let error as InboxError { throw error } catch { throw .file("Cannot read \(url.lastPathComponent): \(error.localizedDescription)") }
    }
}
