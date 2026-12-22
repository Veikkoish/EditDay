import EditDayCore
import Foundation

public struct MotionGCResult: Codable, Sendable, Equatable {
    /// Project-relative paths removed (or, with `dryRun`, that would be).
    public var removed: [String]
    public var bytes: Int
    public var dryRun: Bool

    public var humanLines: [String] {
        guard !removed.isEmpty else { return ["nothing to remove"] }
        let verb = dryRun ? "would remove" : "removed"
        var lines = ["\(verb) \(removed.count) file\(removed.count == 1 ? "" : "s"), \(Format.number(Double(bytes) / 1e6, 1)) MB"]
        lines += removed.prefix(25).map { "  \($0)" }
        return lines
    }
}

/// Deletes cached motion renders nobody references. Only regular `.mov` files directly inside `assets/motion/`
/// (plus their sidecars) are candidates; `assets/motion/src/`, symlinks and everything else are never touched.
public enum MotionGC {
    public static let historyWindow = 20
    public static let autoLimitBytes = 1_000_000_000
    /// A render writes its file before project.json references it; younger files are left alone.
    static let grace: TimeInterval = 600

    struct Candidate { var name: String; var url: URL; var bytes: Int; var modified: Date }

    /// Every unreferenced cached render.
    public static func gc(projectDir: URL, dryRun: Bool, now: Date = Date()) throws(PipelineError) -> MotionGCResult {
        remove(try candidates(projectDir: projectDir, now: now), dryRun: dryRun)
    }

    /// After a render: when `assets/motion/` exceeds `limit`, deletes unreferenced renders, oldest first, until it fits.
    public static func autoGC(projectDir: URL, limit: Int = autoLimitBytes, now: Date = Date()) throws(PipelineError) -> MotionGCResult {
        let all = files(projectDir: projectDir)
        var total = all.reduce(0) { $0 + $1.bytes }
        guard total > limit else { return MotionGCResult(removed: [], bytes: 0, dryRun: false) }
        var chosen: [Candidate] = []
        for c in try candidates(projectDir: projectDir, now: now).sorted(by: { $0.modified < $1.modified }) {
            guard total > limit else { break }
            chosen.append(c)
            total -= c.bytes
        }
        return remove(chosen, dryRun: false)
    }

    static func candidates(projectDir: URL, now: Date) throws(PipelineError) -> [Candidate] {
        let all = files(projectDir: projectDir)
        guard !all.isEmpty else { return [] }
        let texts = try referenceTexts(projectDir: projectDir)
        return all.filter { file in
            guard now.timeIntervalSince(file.modified) >= grace else { return false }
            let name = file.name.lowercased()
            return !texts.contains { $0.contains(name) }
        }
    }

    /// Regular `.mov` files directly in `folder`; nothing when that folder is missing or outside the project.
    static func files(projectDir: URL, folder: String = MotionPieces.folder) -> [Candidate] {
        let dir = projectDir.appendingPathComponent(folder, isDirectory: true)
        let fm = FileManager.default
        guard !RenderInputs.isOutside(asset: folder, projectDir: projectDir),
              (try? fm.attributesOfItem(atPath: dir.path))?[.type] as? FileAttributeType == .typeDirectory,
              let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }
        return names.sorted().compactMap { name in
            guard name.lowercased().hasSuffix(".mov"), !name.hasPrefix(".") else { return nil }
            let url = dir.appendingPathComponent(name)
            // attributesOfItem does not follow symlinks.
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular else { return nil }
            return Candidate(name: name, url: url, bytes: attrs[.size] as? Int ?? 0,
                             modified: attrs[.modificationDate] as? Date ?? Date())
        }
    }

    /// Lowercased raw text of project.json and the snapshots of the newest `historyWindow` versions. A raw text
    /// search, so a snapshot that no longer decodes still protects its files; an unreadable one aborts the gc.
    static func referenceTexts(projectDir: URL) throws(PipelineError) -> [String] {
        let store = ProjectStore(directory: projectDir)
        let history = store.historyDir
        var urls = [projectDir.appendingPathComponent("project.json")]
        let fm = FileManager.default
        if fm.fileExists(atPath: history.path) {
            let names: [String]
            do { names = try fm.contentsOfDirectory(atPath: history.path) } catch {
                throw .user("cannot read .history, nothing removed: \(error.localizedDescription)")
            }
            let snapshots = names.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }
                .map { (name: $0, version: Int($0.prefix(while: \.isNumber)) ?? Int.max) }
            let newest = Set(Set(snapshots.map(\.version)).sorted().suffix(historyWindow))
            urls += snapshots.filter { newest.contains($0.version) }.map { history.appendingPathComponent($0.name) }
        }
        var texts: [String] = []
        for url in urls {
            do { texts.append(try String(contentsOf: url, encoding: .utf8).lowercased()) } catch {
                throw .user("cannot read \(url.lastPathComponent), nothing removed: \(error.localizedDescription)")
            }
        }
        return texts
    }

    static func remove(_ candidates: [Candidate], folder: String = MotionPieces.folder, dryRun: Bool) -> MotionGCResult {
        let fm = FileManager.default
        var removed: [String] = [], bytes = 0
        for c in candidates {
            if !dryRun {
                guard (try? fm.removeItem(at: c.url)) != nil else { continue }
                let sidecar = AssetSource.sidecarURL(for: c.url)
                if (try? fm.attributesOfItem(atPath: sidecar.path))?[.type] as? FileAttributeType == .typeRegular {
                    try? fm.removeItem(at: sidecar)
                }
            }
            removed.append("\(folder)/\(c.name)")
            bytes += c.bytes
        }
        return MotionGCResult(removed: removed, bytes: bytes, dryRun: dryRun)
    }
}
