import EditDayCore
import Foundation

/// Failures of the footage index. Crosses the `FootageSearching` boundary as `PipelineError.user`.
public enum FootageIndexError: Error, Equatable, Sendable {
    case notADirectory(String)
    case io(path: String, message: String)
    case cancelled

    public var message: String {
        switch self {
        case .notADirectory(let p): "footage folder not found: \(p)"
        case .io(let p, let m): "footage index: \(p): \(m)"
        case .cancelled: "footage indexing cancelled"
        }
    }
}

/// On-disk footage index: `<EDITDAY_HOME>/cache/footage/index.json`.
public struct FootageIndexFile: Codable, Sendable, Equatable {
    public struct Sample: Codable, Sendable, Equatable {
        /// Seconds into the file.
        public var t: Double
        /// Whole-frame dHash, 16 hex digits.
        public var dhash: String
        /// dHashes of 9:16 cover crops (left, center, right) of a wider frame, as a vertical edit shows it.
        public var crops: [String]?
        public var words: [String]
    }

    public struct Entry: Codable, Sendable, Equatable {
        public var path: String
        public var size: Int64
        public var mtime: Double
        public var duration: Double
        public var samples: [Sample]
    }

    public var entries: [Entry]
    public init(entries: [Entry] = []) { self.entries = entries }
}

/// Footage index (filename + OCR + dHash, 1 sample per second), updated incrementally by (path, size, mtime).
public struct FootageIndex: FootageSearching {
    public var paths: EditDayPaths

    public init(paths: EditDayPaths = EditDayPaths()) { self.paths = paths }

    public var file: URL { paths.cacheDir.appendingPathComponent("footage/index.json") }

    /// A missing index is empty. Blocking read.
    public func load() throws(FootageIndexError) -> FootageIndexFile {
        guard FileManager.default.fileExists(atPath: file.path) else { return FootageIndexFile() }
        do { return try JSONDecoder().decode(FootageIndexFile.self, from: Data(contentsOf: file)) } catch {
            throw .io(path: file.path, message: "unreadable (delete it and run eday broll index): \(error.localizedDescription)")
        }
    }

    func save(_ index: FootageIndexFile) throws(FootageIndexError) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try enc.encode(index).write(to: file, options: .atomic)
        } catch { throw .io(path: file.path, message: error.localizedDescription) }
    }

    public func search(_ query: String, limit: Int) async throws(PipelineError) -> [BrollHit] {
        let this = self
        do throws(FootageIndexError) {
            return try await BlockingIO.run { _ throws(FootageIndexError) in
                FootageSearcher(index: try this.load()).search(query, limit: limit)
            }
        } catch { throw .user(error.message) }
    }
}
