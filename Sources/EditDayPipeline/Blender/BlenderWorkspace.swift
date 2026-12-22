import CryptoKit
import EditDayCore
import EditDayGraphics
import EditDayMedia
import EditDayServices
import Foundation

/// Blender's side of the cache (`$EDITDAY_HOME/cache/blender/`): what files contain, their frozen working copies, and
/// the frames of renders in progress. Originals are only ever read.
struct BlenderWorkspace: Sendable {
    let paths: EditDayPaths
    let renderer: any BlenderRendering
    /// Free space that must remain after a render.
    var diskFloor = 8_000_000_000
    var freeSpace: @Sendable () -> Int = BlenderWorkspace.systemFreeSpace

    static let keep: TimeInterval = 7 * 86_400

    var root: URL { paths.cacheDir.appendingPathComponent("blender", isDirectory: true) }
    var scenes: URL { root.appendingPathComponent("scenes", isDirectory: true) }
    var frames: URL { root.appendingPathComponent("frames", isDirectory: true) }
    /// Copies of open files with unsaved changes, saved here by the agent. Never deleted: they may be the only record of
    /// what a clip shows, and any project may still need them.
    var open: URL { root.appendingPathComponent("open", isDirectory: true) }
    var log: URL { root.appendingPathComponent("blender.log") }

    struct WorkingCopy: Sendable, Equatable {
        var file: URL
        /// Digest of what the copy was made from, wherever those files are.
        var content: String
        var notes: [String]
    }

    // MARK: - Files

    static func digest(_ value: some Encodable) throws(PipelineError) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do { return SHA256.hash(data: try encoder.encode(value)).prefix(12).map { String(format: "%02x", $0) }.joined() } catch {
            throw .user("cannot describe the render: \(error.localizedDescription)")
        }
    }

    func contentHash(_ url: URL) throws(PipelineError) -> String {
        do { return try ContentHashCache(directory: paths.cacheDir.appendingPathComponent("content-hashes", isDirectory: true)).sha256(url) } catch {
            throw .media(error)
        }
    }

    private var identity: [String] { [renderer.version ?? "none", renderer.scriptsDigest] }

    /// Reads `blend` once per saved version.
    func inspect(_ blend: URL) async throws(PipelineError) -> BlenderFileReport {
        guard renderer.version != nil else { throw .blender(.notInstalled) }
        let key = try Self.digest([blend.path, try contentHash(blend)] + identity)
        let cached = root.appendingPathComponent("inspect/\(key).json")
        if let data = try? Data(contentsOf: cached), let report = try? JSONDecoder().decode(BlenderFileReport.self, from: data) { return report }
        let value = try await run(.inspect, blend: blend, job: [:])
        do {
            let data = try JSONEncoder().encode(value)
            let report = try JSONDecoder().decode(BlenderFileReport.self, from: data)
            try? FileManager.default.createDirectory(at: cached.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: cached, options: .atomic)
            return report
        } catch { throw .user("cannot read what Blender said about \(blend.lastPathComponent): \(error)") }
    }

    /// The working copy of a scene: modifiers frozen, hidden cutters dropped. Made once per saved version of the file and
    /// the files it links to.
    func workingCopy(of blend: URL, scene: String?) async throws(PipelineError) -> WorkingCopy {
        let report = try await inspect(blend)
        if let scene, !report.scenes.contains(where: { $0.name == scene }) {
            throw .user("no scene '\(scene)' in \(blend.lastPathComponent) (scenes: \(report.scenes.map(\.name).joined(separator: ", ")))")
        }
        var parts = [scene ?? "", try contentHash(blend)] + identity
        for path in report.libraries + report.images {
            let url = URL(fileURLWithPath: path)
            parts.append(url.lastPathComponent + "=" + (FileManager.default.fileExists(atPath: path) ? ((try? contentHash(url)) ?? "unreadable") : "missing"))
        }
        let content = try Self.digest(parts)
        // The copy itself points to the linked files where they are now, so a moved model gets a new one.
        let key = try Self.digest([content, blend.path] + report.libraries + report.images)
        let folder = scenes.appendingPathComponent(key, isDirectory: true), file = folder.appendingPathComponent("scene.blend")
        let notesFile = folder.appendingPathComponent("notes.json")
        if FileManager.default.fileExists(atPath: file.path), let data = try? Data(contentsOf: notesFile),
           let notes = try? JSONDecoder().decode([String].self, from: data) {
            touch(folder)
            return WorkingCopy(file: file, content: content, notes: notes)
        }
        try checkSpace(for: 2 * Self.size(blend), what: "the working copy of \(blend.lastPathComponent)")
        var job: [String: JSONValue] = ["output": .string(file.path)]
        if let scene { job["scene"] = .string(scene) }
        let result = try await run(.prepare, blend: blend, job: job)
        let notes = report.notes + (result["notes"]?.arrayValue ?? []).compactMap(\.stringValue)
        do { try JSONEncoder().encode(notes).write(to: notesFile, options: .atomic) } catch {
            throw .user("cannot write the working copy: \(error.localizedDescription)")
        }
        return WorkingCopy(file: file, content: content, notes: notes)
    }

    func run(_ script: BlenderScript, blend: URL?, job: [String: JSONValue],
             onFrame: (@Sendable (Int, Double) -> Void)? = nil) async throws(PipelineError) -> JSONValue {
        trimLog()
        do { return try await renderer.run(script, blend: blend, job: job, log: log, onFrame: onFrame) } catch { throw .blender(error) }
    }

    // MARK: - One at a time

    /// Two Blender jobs together are slower than one after the other and can fill the memory: waits for the other one.
    func alone<T: Sendable>(waiting: (@Sendable () -> Void)? = nil, _ body: () async throws(PipelineError) -> T) async throws(PipelineError) -> T {
        let url = root.appendingPathComponent("render.lock")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let lock: FileLock
        do throws(SocialError) {
            do { lock = try await FileLock.acquire(at: url, timeout: .milliseconds(100)) } catch SocialError.inFlight {
                waiting?()
                lock = try await FileLock.acquire(at: url, timeout: .seconds(3600))
            }
        } catch {
            if error == .cancelled { throw .blender(.cancelled) }
            throw .user(error == .inFlight ? "another Blender render has been running for an hour; try again later" : "cannot start Blender: \(error)")
        }
        defer { withExtendedLifetime(lock) {} }
        sweep()
        return try await body()
    }

    // MARK: - Space

    static func systemFreeSpace() -> Int {
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage.map(Int.init) ?? .max
    }

    static func size(_ url: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0 }

    func checkSpace(for bytes: Int, what: String) throws(PipelineError) {
        let free = freeSpace()
        guard free - bytes >= diskFloor else {
            let gb = { (n: Int) in Format.number(Double(n) / 1e9, 1) }
            throw .user("not enough disk space for \(what): it needs about \(gb(bytes)) GB and \(gb(diskFloor)) GB must stay free; \(gb(free)) GB is free")
        }
    }

    private func touch(_ url: URL) { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path) }

    /// Drops working copies, unfinished frames and leftovers of crashed jobs nobody touched for a week.
    func sweep(now: Date = Date()) {
        let fm = FileManager.default
        for folder in [scenes, frames, root.appendingPathComponent("inspect", isDirectory: true), root.appendingPathComponent("jobs", isDirectory: true)] {
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
                let url = folder.appendingPathComponent(name)
                guard let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
                      now.timeIntervalSince(modified) > Self.keep else { continue }
                try? fm.removeItem(at: url)
            }
        }
    }

    private func trimLog() {
        if Self.size(log) > 5_000_000 { try? FileManager.default.removeItem(at: log) }
    }
}
