import EditDayCore
import EditDayMedia
import EditDayServices
import Foundation
import Synchronization

public struct IngestSummary: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var id: String
        public var file: String
        public var width: Int?
        public var height: Int?
        public var fps: Double?
        public var duration: Double
        public var rotation: Int
        public var role: String
    }

    public var added: [Item]
    public var alreadyIngested: [String]
    public var version: Int

    public var humanLines: [String] {
        var lines: [String] = []
        if !added.isEmpty {
            lines.append("ingested \(added.count) file\(added.count == 1 ? "" : "s"):")
            for i in added {
                let size = Format.size(i.width, i.height)
                let fps = i.fps.map { " \(Format.number($0))fps" } ?? ""
                lines.append("  \(i.id) \(i.file) \(size)\(fps) \(Format.number(i.duration, 1))s rot \(Format.rotation(i.rotation)) [\(i.role)]")
            }
        }
        for f in alreadyIngested { lines.append("already ingested: \(f)") }
        if added.isEmpty && alreadyIngested.isEmpty { lines.append("nothing to ingest") }
        return lines
    }
}

public struct Ingest: Sendable {
    public var paths: EditDayPaths
    public var mediaStore: any MediaStore

    public init(paths: EditDayPaths, mediaStore: any MediaStore = LocalMediaStore()) {
        self.paths = paths
        self.mediaStore = mediaStore
    }

    struct Prepared: Sendable {
        var name: String
        var mediaId: String
        var relPath: String
        var info: MediaInfo
    }

    /// `placeOnTimeline` false leaves the timeline of a project's first footage empty instead of the implicit
    /// whole talent clip. A project that already has sources keeps its timeline as it is.
    /// `progress` receives 0…1 while the files are read, then again from 0 while they are copied.
    public func run(files: [URL], copy: Bool, projectDir: URL, placeOnTimeline: Bool = true,
                    progress: (@Sendable (IngestStep, Double) -> Void)? = nil) async throws(PipelineError) -> IngestSummary {
        let store = ProjectStore(directory: projectDir)
        let existing = try wrapStore { () throws(StoreError) in try store.load() }
        var knownIds = Set(existing.sources.map(\.mediaId))
        var skipped: [String] = []

        let urls = files.map(\.standardizedFileURL)
        for url in urls {
            var folder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) else { throw .mediaStore(.sourceMissing(path: url.path)) }
            if folder.boolValue { throw .user("\(url.lastPathComponent) is a folder; add the files in it") }
        }

        // 1. Hash (max 2 at a time, off the caller's executor).
        let hashCache = ContentHashCache(directory: paths.cacheDir.appendingPathComponent("content-hashes", isDirectory: true))
        var hashes: [String] = []
        let sizes = urls.map(Self.size)
        let reading = ByteProgress(total: sizes.reduce(0, +)) { progress?(.reading, $0) }
        for r in await Self.boundedMap(Array(zip(urls, sizes)), { url, size in
            Result { () throws(MediaError) in
                let hash = try hashCache.sha256(url) { reading.set($0 * size, for: url) }
                reading.set(size, for: url)
                return hash
            }
        }) {
            switch r {
            case .success(let h): hashes.append(h)
            case .failure(let error): throw .media(error)
            }
        }
        // 2. Dedupe against existing sources (and within this batch) before touching media/.
        var fresh: [(url: URL, mediaId: String)] = []
        for (url, mediaId) in zip(urls, hashes) {
            if knownIds.contains(mediaId) { skipped.append(url.lastPathComponent); continue }
            knownIds.insert(mediaId)
            fresh.append((url, mediaId))
        }
        guard !fresh.isEmpty else {
            return IngestSummary(added: [], alreadyIngested: skipped, version: existing.version)
        }
        // 3. Probe new files, then import into media/.
        var infos: [MediaInfo] = []
        for r in await Self.boundedMap(fresh.map(\.url), { url in
            await Self.probeResult(url)
        }) {
            switch r {
            case .success(let info): infos.append(info)
            case .failure(let error): throw .media(error)
            }
        }
        var prepared: [Prepared] = []
        let copying = ByteProgress(total: fresh.reduce(0) { $0 + Self.size($1.url) }) { progress?(.copying, $0) }
        for (f, info) in zip(fresh, infos) {
            let rel: String
            let size = Self.size(f.url)
            do {
                rel = try mediaStore.importMedia(f.url, intoProject: projectDir, copy: copy) { copying.set($0 * size, for: f.url) }
            } catch { throw .mediaStore(error) }
            copying.set(size, for: f.url)
            prepared.append(Prepared(name: f.url.lastPathComponent, mediaId: f.mediaId, relPath: rel, info: info))
        }

        var items: [IngestSummary.Item] = []
        let updated = try wrapStore { () throws(StoreError) in
            try store.mutate(command: "ingest") { project in
                items = []
                if !placeOnTimeline, project.sources.isEmpty, project.cuts.isEmpty { project.timelineCleared = true }
                for p in prepared {
                    // Another process may have added the same media since we loaded.
                    if project.sources.contains(where: { $0.mediaId == p.mediaId }) { continue }
                    let id = Self.nextId(in: project.sources)
                    let hasTalent = project.sources.contains { $0.role == .talent }
                    let role: SourceRole = (p.info.hasVideo && !hasTalent) ? .talent : .broll
                    let size = p.info.displaySize
                    project.sources.append(Source(
                        id: id, mediaId: p.mediaId, path: p.relPath, role: role, rotation: p.info.rotation,
                        duration: p.info.duration, display: size.map { PixelSize(width: $0.width, height: $0.height) },
                        fps: p.info.fps, hasAudio: p.info.hasAudio))
                    items.append(.init(
                        id: id, file: p.name, width: size?.width, height: size?.height, fps: p.info.fps,
                        duration: p.info.duration, rotation: p.info.rotation, role: role.rawValue))
                }
                return "ingested " + items.map { "\($0.id) \($0.file)" }.joined(separator: ", ")
            }
        }
        return IngestSummary(added: items, alreadyIngested: skipped, version: updated.version)
    }

    private static func size(_ url: URL) -> Double {
        let path = url.resolvingSymlinksInPath().path
        return ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.doubleValue ?? 0
    }

    static func probeResult(_ url: URL) async -> Result<MediaInfo, MediaError> {
        do { return .success(try await MediaProbe.probe(url)) } catch { return .failure(error) }
    }

    /// Maps `inputs` with at most 2 operations in flight; results keep input order.
    static func boundedMap<I: Sendable, O: Sendable>(
        _ inputs: [I], _ op: @escaping @Sendable (I) async -> Result<O, MediaError>
    ) async -> [Result<O, MediaError>] {
        var results = [Result<O, MediaError>?](repeating: nil, count: inputs.count)
        await withTaskGroup(of: (Int, Result<O, MediaError>).self) { group in
            var next = 0
            func launch() {
                guard next < inputs.count else { return }
                let i = next, input = inputs[next]
                next += 1
                group.addTask {
                    (i, await op(input))
                }
            }
            for _ in 0..<min(2, inputs.count) { launch() }
            while let (i, r) = await group.next() {
                results[i] = r
                launch()
            }
        }
        return results.enumerated().map { i, result in
            // Every index is launched and awaited above; report a gap as a failure instead of trapping.
            guard let result else { return .failure(.io(path: "\(inputs[i])", message: "no result for this file")) }
            return result
        }
    }

    /// "a"…"z", then "s27", "s28"…
    static func nextId(in sources: [Source]) -> String {
        let used = Set(sources.map(\.id))
        for scalar in "abcdefghijklmnopqrstuvwxyz" where !used.contains(String(scalar)) { return String(scalar) }
        var n = 27
        while used.contains("s\(n)") { n += 1 }
        return "s\(n)"
    }
}

public enum IngestStep: Sendable, Equatable { case reading, copying }

/// Adds up how far several files are, by size.
private final class ByteProgress: Sendable {
    private let total: Double
    private let done = Mutex<[URL: Double]>([:])
    private let report: @Sendable (Double) -> Void

    init(total: Double, report: @escaping @Sendable (Double) -> Void) {
        self.total = max(1, total)
        self.report = report
    }

    func set(_ bytes: Double, for url: URL) {
        let sum = done.withLock { done in
            done[url] = bytes
            return done.values.reduce(0, +)
        }
        report(min(1, sum / total))
    }
}
