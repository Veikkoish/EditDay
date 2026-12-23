import Foundation

/// `$EDITDAY_HOME/active.json`: the project open in the app (eday defaults to it).
public struct ActiveProject: Codable, Sendable, Equatable {
    /// Absolute path of the project directory.
    public var path: String
    public var setAt: Date

    /// `setAt` is truncated to whole seconds so it round-trips through ISO 8601.
    public init(path: String, setAt: Date = Date()) {
        self.path = path
        self.setAt = Date(timeIntervalSince1970: setAt.timeIntervalSince1970.rounded(.down))
    }

    enum CodingKeys: String, CodingKey { case path, setAt }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        let raw = try c.decode(String.self, forKey: .setAt)
        if let date = try? Date(raw, strategy: .iso8601) {
            setAt = date
        } else {
            setAt = try Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path)
        try c.encode(setAt.formatted(.iso8601), forKey: .setAt)
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    /// Returns nil if no project is active.
    public static func load(paths: EditDayPaths) throws(StoreError) -> ActiveProject? {
        let url = paths.activeFile
        guard FileIO.exists(url) else { return nil }
        let data = try FileIO.read(url)
        do {
            return try JSONDecoder().decode(ActiveProject.self, from: data)
        } catch {
            throw .decode(path: url.path, message: ReadableDecoding.message(error))
        }
    }

    // One JSON string per line. A damaged entry cannot hide the rest of the library.
    private static func history(_ paths: EditDayPaths) -> URL {
        paths.activeFile.deletingLastPathComponent().appendingPathComponent("projects.jsonl")
    }

    public static func remembered(_ paths: EditDayPaths) throws(StoreError) -> (locations: Set<String>, damaged: Bool) {
        let file = history(paths)
        guard FileIO.exists(file) else { return ([], false) }
        var result = Set<String>()
        var damaged = false
        for line in try FileIO.read(file).split(separator: 10) {
            guard let path = try? JSONDecoder().decode(String.self, from: Data(line)), path.hasPrefix("/") else {
                damaged = true
                continue
            }
            result.insert(URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path)
        }
        return (result, damaged)
    }

    public func save(paths: EditDayPaths) throws(StoreError) {
        let file = Self.history(paths)
        try FileIO.createDirectory(file.deletingLastPathComponent())
        let lock = try FileLock.acquire(at: file.appendingPathExtension("lock"), timeout: 5)
        defer { lock.release() }
        var known = try Self.remembered(paths).locations
        var data = FileIO.exists(file) ? try FileIO.read(file) : Data()
        let previous = try Self.load(paths: paths)
        for location in [previous?.url, url].compactMap({ $0?.standardizedFileURL.path }) where known.insert(location).inserted {
            if !data.isEmpty && data.last != 10 { data.append(10) }
            do { data.append(try JSONEncoder().encode(location)) }
            catch { throw .io(path: file.path, message: error.localizedDescription) }
            data.append(10)
        }
        try FileIO.writeAtomically(data, to: file)
        try FileIO.writeAtomically(try ProjectCoding.encodeCanonical(self), to: paths.activeFile)
    }

    public static func forget(_ directory: URL, paths: EditDayPaths) throws(StoreError) {
        let file = history(paths)
        try FileIO.createDirectory(file.deletingLastPathComponent())
        let lock = try FileLock.acquire(at: file.appendingPathExtension("lock"), timeout: 5)
        defer { lock.release() }
        let path = directory.standardizedFileURL.path
        if try load(paths: paths)?.url.standardizedFileURL.path == path { try clear(paths: paths) }
        guard FileIO.exists(file) else { return }
        var retained = Data()
        for line in try FileIO.read(file).split(separator: 10) {
            if let value = try? JSONDecoder().decode(String.self, from: Data(line)),
               URL(fileURLWithPath: value).standardizedFileURL.path == path { continue }
            retained.append(contentsOf: line)
            retained.append(10)
        }
        try FileIO.writeAtomically(retained, to: file)
    }

    /// Follows a moved project folder: rewrites its remembered location and, if it was active, the active marker.
    public static func relocate(from old: URL, to new: URL, paths: EditDayPaths) throws(StoreError) {
        let file = history(paths)
        try FileIO.createDirectory(file.deletingLastPathComponent())
        let lock = try FileLock.acquire(at: file.appendingPathExtension("lock"), timeout: 5)
        defer { lock.release() }
        let oldPath = old.standardizedFileURL.path, newPath = new.standardizedFileURL.path
        func line(_ path: String) throws(StoreError) -> Data {
            do { return try JSONEncoder().encode(path) + Data([10]) }
            catch { throw .io(path: file.path, message: error.localizedDescription) }
        }
        var data = Data()
        for entry in FileIO.exists(file) ? try FileIO.read(file).split(separator: 10) : [] {
            if let value = try? JSONDecoder().decode(String.self, from: Data(entry)) {
                let path = URL(fileURLWithPath: value).standardizedFileURL.path
                if path == oldPath || path == newPath { continue }
            }
            data.append(contentsOf: entry)
            data.append(10)
        }
        data.append(try line(newPath))
        try FileIO.writeAtomically(data, to: file)
        guard let active = try load(paths: paths), active.url.standardizedFileURL.path == oldPath else { return }
        let moved = ActiveProject(path: newPath, setAt: active.setAt)
        try FileIO.writeAtomically(try ProjectCoding.encodeCanonical(moved), to: paths.activeFile)
    }

    public static func clear(paths: EditDayPaths) throws(StoreError) {
        let url = paths.activeFile
        guard FileIO.exists(url) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw .io(path: url.path, message: error.localizedDescription)
        }
    }
}
