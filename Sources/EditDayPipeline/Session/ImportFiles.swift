import EditDayCore
import EditDayMedia
import Foundation
import UniformTypeIdentifiers

public struct ImportSummary: Codable, Sendable, Equatable {
    /// Id of the project created for the drop (nil if an open project was used).
    public var createdProject: String?
    /// The project the files went into.
    public var projectDir: String
    /// Ingested media (source ids + files) and media already in the project.
    public var ingest: IngestSummary?
    /// Script file set as `script.md`.
    public var script: String?
    /// Images copied to `assets/inbox/` (relative paths).
    public var images: [String]
    /// Audio files copied to `assets/inbox/` (relative paths).
    public var audio: [String]
    /// Files with an unsupported type.
    public var skipped: [String]

    public var humanLines: [String] {
        var lines: [String] = []
        if let createdProject { lines.append("created project \(createdProject)") }
        lines += ingest?.humanLines ?? []
        if let script { lines.append("script set: \(script)") }
        if !images.isEmpty { lines.append("images → assets/inbox: \(images.count)") }
        if !audio.isEmpty { lines.append("audio → assets/inbox: \(audio.count)") }
        for s in skipped { lines.append("skipped (unsupported): \(s)") }
        return lines
    }
}

/// Drop / ⌘V import: movies → (NewProject if none open) + Ingest; `.md`/`.txt` → `script set`;
/// images and audio (e.g. `.m4a`) → copied as they are to `assets/inbox/` (unique names). Other files are skipped.
/// Audio is not a source: it has no picture, so it goes on an audio track when dragged to the timeline.
public struct ImportFiles: Sendable {
    public enum Kind: String, Sendable, Equatable { case movie, script, image, audio, unsupported }

    public var paths: EditDayPaths
    public init(paths: EditDayPaths) { self.paths = paths }

    public static func kind(of url: URL) -> Kind {
        let ext = url.pathExtension.lowercased()
        if ["md", "markdown", "txt"].contains(ext) { return .script }
        // macOS does not know MKV; as a movie it gets a message that says what to do.
        if ext == "mkv" { return .movie }
        guard let type = UTType(filenameExtension: ext) else { return .unsupported }
        // Before the movie check: audio types also conform to `audiovisualContent`.
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .movie) || type.conforms(to: .audiovisualContent) { return .movie }
        if type.conforms(to: .image) { return .image }
        return .unsupported
    }

    /// `projectDir` nil: a project named after the first movie is created in `projectsDir` (default: config
    /// projectsDir) and becomes active; without movies that is `.noActiveProject`.
    public func run(files: [URL], projectDir: URL?, projectsDir: URL? = nil, copy: Bool = false,
                    progress: (@Sendable (IngestStep, Double) -> Void)? = nil)
        async throws(PipelineError) -> ImportSummary
    {
        let kinds = files.map { ($0, Self.kind(of: $0)) }
        let movies = kinds.filter { $0.1 == .movie }.map(\.0)
        var created: String?
        let dir: URL
        if let projectDir {
            dir = projectDir
        } else {
            guard let first = movies.first else { throw .noActiveProject }
            // Before the project exists: a video that cannot be opened must not leave an empty one behind.
            do { _ = try await MediaProbe.probe(first) } catch { throw .media(error) }
            let root = try Self.projectsRoot(projectsDir, paths: paths)
            let base = first.deletingPathExtension().lastPathComponent
            let name = ProjectFolder.freeTitle(base, in: root) ?? "import"
            let summary = try NewProject(paths: paths).run(name: name, projectsDir: root)
            created = summary.id
            dir = URL(fileURLWithPath: summary.path, isDirectory: true)
        }
        var ingest: IngestSummary?
        if !movies.isEmpty {
            ingest = try await Ingest(paths: paths).run(
                files: movies, copy: copy, projectDir: dir, placeOnTimeline: false, progress: progress)
        }
        var script: String?
        if let file = kinds.last(where: { $0.1 == .script })?.0 {
            _ = try ScriptSet(paths: paths).run(file: file, projectDir: dir)
            script = file.lastPathComponent
        }
        var images: [String] = []
        for (url, kind) in kinds where kind == .image {
            images.append(try Self.copyToInbox(url, projectDir: dir))
        }
        var audio: [String] = []
        for (url, kind) in kinds where kind == .audio {
            audio.append(try Self.copyToInbox(url, projectDir: dir))
        }
        return ImportSummary(createdProject: created, projectDir: dir.standardizedFileURL.path, ingest: ingest,
                             script: script, images: images, audio: audio,
                             skipped: kinds.filter { $0.1 == .unsupported }.map(\.0.lastPathComponent))
    }

    /// `explicit`, else config projectsDir.
    static func projectsRoot(_ explicit: URL?, paths: EditDayPaths) throws(PipelineError) -> URL {
        if let explicit { return explicit }
        return try wrapStore { () throws(StoreError) in try Config.load(paths: paths).projectsURL(paths: paths) }
    }

    static func copyToInbox(_ url: URL, projectDir: URL) throws(PipelineError) -> String {
        let inbox = projectDir.appendingPathComponent("assets/inbox", isDirectory: true)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { throw .mediaStore(.sourceMissing(path: url.path)) }
        do {
            try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
            let stem = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
            var dest = inbox.appendingPathComponent(url.lastPathComponent)
            var n = 2
            while fm.fileExists(atPath: dest.path) {
                dest = inbox.appendingPathComponent(ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)")
                n += 1
            }
            try fm.copyItem(at: url, to: dest)
            return "assets/inbox/\(dest.lastPathComponent)"
        } catch {
            throw .mediaStore(.io(path: url.path, message: error.localizedDescription))
        }
    }
}
