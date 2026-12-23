import EditDayCore
import EditDayVision
import Foundation

public struct FootageIndexSummary: Codable, Sendable, Equatable {
    public var dir: String
    public var files: Int
    public var indexed: Int
    public var reused: Int
    public var removed: Int
    public var seconds: Double
    public var failed: [String]
    public var indexFile: String

    public var humanLines: [String] {
        var lines = ["\(files) files (\(String(format: "%.0f", seconds / 60)) min): \(indexed) indexed, \(reused) unchanged, \(removed) removed",
                     indexFile]
        lines += failed.prefix(8).map { "skipped \($0)" }
        return lines
    }
}

extension FootageIndex {
    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]

    struct Found: Sendable, Equatable {
        var path: String
        var size: Int64
        var mtime: Double
    }

    static func normalizedDir(_ dir: URL) -> String { dir.resolvingSymlinksInPath().standardizedFileURL.path }

    static func contains(dir: String, path: String) -> Bool {
        path.hasPrefix(dir.hasSuffix("/") ? dir : dir + "/")
    }

    static func scan(dir: String, isCancelled: () -> Bool = { false }) throws(FootageIndexError) -> [Found] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { throw .notADirectory(dir) }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = fm.enumerator(at: URL(fileURLWithPath: dir, isDirectory: true), includingPropertiesForKeys: keys,
                                         options: [.skipsHiddenFiles]) else {
            throw .io(path: dir, message: "cannot list folder")
        }
        var out: [Found] = []
        for case let url as URL in walker where videoExtensions.contains(url.pathExtension.lowercased()) {
            if isCancelled() { throw .cancelled }
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            out.append(Found(path: url.resolvingSymlinksInPath().path, size: Int64(v.fileSize ?? 0),
                             mtime: v.contentModificationDate?.timeIntervalSince1970 ?? 0))
        }
        return out.sorted { $0.path < $1.path }
    }

    static let saveEveryFiles = 10
    static let saveEverySeconds = 30.0

    static func shouldSave(unsaved: Int, secondsSinceSave: Double) -> Bool {
        unsaved > 0 && (unsaved >= saveEveryFiles || secondsSinceSave >= saveEverySeconds)
    }

    /// Saves off the cooperative pool. Deliberately ignores cancellation: it is also the flush of a cancelled run.
    private func flush(_ index: FootageIndexFile) async throws(FootageIndexError) {
        try await BlockingIO.run { _ throws(FootageIndexError) in try save(index) }
    }

    /// Indexes new and changed videos under `dir` and drops entries of deleted ones. The index is saved every
    /// `saveEveryFiles` files or `saveEverySeconds`, at the end and on cancel. Footage is only read.
    public func update(dir: URL, progress: @Sendable (String) -> Void = { _ in }) async throws(FootageIndexError) -> FootageIndexSummary {
        let root = Self.normalizedDir(dir)
        let loaded = try await BlockingIO.run { flag throws(FootageIndexError) in
            (try Self.scan(dir: root, isCancelled: { flag.isCancelled }), try self.load())
        }
        let found = loaded.0
        var index = loaded.1
        let present = Set(found.map(\.path))
        let before = index.entries.count
        index.entries.removeAll { Self.contains(dir: root, path: $0.path) && !present.contains($0.path) }
        let removed = before - index.entries.count

        var indexed = 0, reused = 0, failed: [String] = []
        var unsaved = removed
        var lastSave = Date()
        for (n, f) in found.enumerated() {
            if Task.isCancelled {
                if unsaved > 0 { try await flush(index) }
                throw .cancelled
            }
            if index.entries.contains(where: { $0.path == f.path && $0.size == f.size && abs($0.mtime - f.mtime) < 0.001 }) {
                reused += 1
                continue
            }
            let name = URL(fileURLWithPath: f.path).lastPathComponent
            progress("[\(n + 1)/\(found.count)] \(name)")
            do {
                let entry = try await Self.index(f)
                index.entries.removeAll { $0.path == f.path }
                index.entries.append(entry)
                index.entries.sort { $0.path < $1.path }
                indexed += 1
                unsaved += 1
            } catch {
                if Task.isCancelled {
                    if unsaved > 0 { try await flush(index) }
                    throw .cancelled
                }
                failed.append("\(name): \(error.localizedDescription)")
            }
            if Self.shouldSave(unsaved: unsaved, secondsSinceSave: Date().timeIntervalSince(lastSave)) {
                try await flush(index)
                unsaved = 0
                lastSave = Date()
            }
        }
        if unsaved > 0 { try await flush(index) }
        let seconds = index.entries.filter { present.contains($0.path) }.reduce(0) { $0 + $1.duration }
        return FootageIndexSummary(dir: root, files: found.count, indexed: indexed, reused: reused, removed: removed,
                                   seconds: seconds, failed: failed, indexFile: file.path)
    }

    static func index(_ f: Found) async throws(VisionError) -> FootageIndexFile.Entry {
        let result = try await FrameSampler.sample(url: URL(fileURLWithPath: f.path), every: 1, maxSide: 960) { image in
            var crops: [String]?
            if Double(image.width) / Double(image.height) > 0.65 {
                crops = [0, 0.5, 1].compactMap { anchor in
                    PerceptualHash.crop(image, aspect: 9.0 / 16, anchor: anchor).map { PerceptualHash.hex(PerceptualHash.dHash($0)) }
                }
            }
            return FootageIndexFile.Sample(t: 0, dhash: PerceptualHash.hex(PerceptualHash.dHash(image)), crops: crops,
                                           words: await FrameText.words(image))
        }
        let samples = result.samples.map { s -> FootageIndexFile.Sample in
            var v = s.value
            v.t = s.t
            return v
        }
        return FootageIndexFile.Entry(path: f.path, size: f.size, mtime: f.mtime, duration: result.duration, samples: samples)
    }
}
