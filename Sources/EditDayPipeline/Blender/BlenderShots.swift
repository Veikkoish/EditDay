import EditDayCore
import EditDayGraphics
import EditDayMedia
import Foundation

public enum BlenderStep: Sendable, Equatable {
    case waiting, measuring, reading, rendering, encoding

    public var title: String {
        switch self {
        case .waiting: "Waiting for another Blender render"
        case .measuring: "Measuring"
        case .reading: "Preparing the model"
        case .rendering: "Rendering"
        case .encoding: "Encoding"
        }
    }

    /// Where `fraction` of this step is in the whole render, so that one bar runs from start to end.
    func overall(_ fraction: Double) -> Double {
        switch self {
        case .waiting, .measuring, .reading: 0
        case .rendering: 0.97 * fraction
        case .encoding: 0.97 + 0.03 * fraction
        }
    }
}

/// Renders shots of Blender models for a project. The agent decides what to show; this finds, renders, encodes and files it.
///
/// A render takes minutes while editing goes on, so it is finished first and then added to the project as it is by then.
public struct BlenderShots: Sendable {
    public typealias Progress = @Sendable (BlenderStep, Double) -> Void

    public static let folder = "media/blender"
    public let projectDir: URL
    let paths: EditDayPaths
    let finder: BlendFinder
    let workspace: BlenderWorkspace

    public init(projectDir: URL, paths: EditDayPaths) {
        self.init(projectDir: projectDir, paths: paths, renderer: BlenderRenderer(), finder: BlendFinder(paths: paths))
    }

    init(projectDir: URL, paths: EditDayPaths, renderer: any BlenderRendering, finder: BlendFinder,
         freeSpace: @escaping @Sendable () -> Int = BlenderWorkspace.systemFreeSpace) {
        self.projectDir = projectDir
        self.paths = paths
        self.finder = finder
        var workspace = BlenderWorkspace(paths: paths, renderer: renderer)
        workspace.freeSpace = freeSpace
        self.workspace = workspace
    }

    // MARK: - Finding

    public func find(_ query: String) throws(PipelineError) -> BlendSearch {
        let project = try loadProject()
        let used = project.sources.compactMap(\.blender).map { url($0.blend) }
        return finder.find(query, projectDir: projectDir, used: used)
    }

    /// The file a request names: a path, or a name that fits one file clearly.
    func locate(_ text: String) throws(PipelineError) -> URL {
        let direct = [projectDir.appendingPathComponent(text), projectDir.appendingPathComponent("blender/\(text)"),
                      projectDir.appendingPathComponent("blender/\(text).blend"), paths.expand(text)]
        for url in direct where url.pathExtension.lowercased() == "blend" && FileManager.default.fileExists(atPath: url.path) { return url.standardizedFileURL }
        guard !text.hasSuffix(".blend") || !text.contains("/") else { throw .user("no file at \(text)") }
        let found = try find(text.replacingOccurrences(of: ".blend", with: ""))
        guard let first = found.matches.first else { throw .user("no .blend file matches '\(text)'; give its path") }
        guard !found.close else {
            throw .user("several files match '\(text)'; ask which one and give its path:\n" + found.matches.prefix(4).map { "  \($0.path)" }.joined(separator: "\n"))
        }
        return URL(fileURLWithPath: first.path)
    }

    public func inspect(_ file: String, progress: Progress? = nil) async throws(PipelineError) -> (path: String, report: BlenderFileReport) {
        let blend = try locate(file)
        let report = try await workspace.alone(waiting: { progress?(.waiting, 0) }) { () async throws(PipelineError) in try await workspace.inspect(blend) }
        return (blend.path, report)
    }

    // MARK: - Rendering

    struct Rendered: Sendable {
        var source: Source
        var cached: Bool
        var frames: Int
        var seconds: Double
        var notes: [String]
    }

    struct Setup: Sendable {
        var copy: BlenderWorkspace.WorkingCopy
        var job: [String: JSONValue]
        var size: PixelSize
        var fps: Double
        var total: Int
    }

    /// Everything about a render but its frames: the working copy and the job for `shot.py`.
    func setup(_ recipe: BlenderRecipe, quality: BlenderQuality, format: EditDayCore.Format) async throws(PipelineError) -> Setup {
        try BlenderShotSettings.check(recipe)
        let (file, note) = try rendered(recipe)
        var copy = try await workspace.workingCopy(of: file, scene: recipe.scene)
        if let note { copy.notes.insert(note, at: 0) }
        let size = quality.size(format.width, format.height), total = max(1, Int((recipe.duration * format.fps).rounded()))
        var job: [String: JSONValue] = [
            "total": .int(Int64(total)), "fps": .number(format.fps), "width": .int(Int64(size.width)), "height": .int(Int64(size.height)),
            "samples": .int(Int64(recipe.samples)), "step": .int(Int64(recipe.step)), "shot": .string(recipe.shot), "look": .string(recipe.look),
            "background": .string(recipe.background), "engine": .string(quality.name == "clay" ? "clay" : "eevee"),
            "subject": .array(recipe.subject.map { .string($0) }), "values": .object(recipe.values),
        ]
        if let scene = recipe.scene { job["scene"] = .string(scene) }
        if let script = recipe.script {
            let file = url(script)
            guard FileManager.default.fileExists(atPath: file.path) else { throw .user("the shot's script is gone: \(script)") }
            job["script"] = .string(file.path)
        }
        return Setup(copy: copy, job: job, size: size, fps: format.fps, total: total)
    }

    /// The file to open: the saved copy of an open file's unsaved state while that is the newer one.
    func rendered(_ recipe: BlenderRecipe) throws(PipelineError) -> (URL, String?) {
        let blend = url(recipe.blend), date = { (u: URL) in (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }
        let saved = date(blend)
        if let path = recipe.copy {
            if let copied = date(url(path)), copied >= saved ?? .distantPast {
                return (url(path), "rendered the open file with its unsaved changes")
            }
            guard saved != nil else { throw .user("the model is gone: \(blend.path)") }
            return (blend, "rendered the saved file; the copy with unsaved changes is \(date(url(path)) == nil ? "gone" : "older")")
        }
        guard saved != nil else { throw .user("the model is gone: \(blend.path)") }
        return (blend, nil)
    }

    /// Renders `frames` of the shot into `media/blender/`, or finds the file from an earlier identical render.
    /// Frames of a cancelled render are kept, so the same request continues where it stopped.
    func render(_ recipe: BlenderRecipe, quality: BlenderQuality, frames range: Range<Int>? = nil, format: EditDayCore.Format, name: String,
                progress: Progress?) async throws(PipelineError) -> Rendered {
        let began = ContinuousClock.now
        progress?(.reading, 0)
        let setup = try await self.setup(recipe, quality: quality, format: format)
        let range = range ?? 0..<setup.total
        let hash = try hash(setup, recipe: recipe, frames: range)

        let relative = "\(Self.folder)/\(Self.slug(name))-\(hash).mov", file = projectDir.appendingPathComponent(relative)
        var recipe = recipe
        recipe.quality = quality.name
        recipe.hash = hash
        recipe.start = Double(range.lowerBound) / setup.fps
        recipe.end = Double(range.upperBound) / setup.fps
        if Task.isCancelled { throw .blender(.cancelled) }  // before a probe that a cancel would fail: the project may use this file
        let fm = FileManager.default
        var cached = fm.fileExists(atPath: file.path), notes = setup.copy.notes, count = 0
        if cached, (try? await probe(file, setup: setup, frames: range.count)) == nil {
            try? fm.removeItem(at: file)  // cut off by a crash; the name promises exactly this content
            cached = false
        }
        if cached {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        } else {
            let made = try await makeFrames(setup, range: range, step: recipe.step, hash: hash, progress: progress)
            notes += made.notes
            count = made.count
            progress?(.encoding, 0)
            try await encode(made.folder, offset: made.offset, setup: setup, range: range, step: recipe.step,
                             transparent: recipe.background == "transparent", to: file, progress: progress)
            try? fm.removeItem(at: made.folder)
        }
        let info = try await probe(file, setup: setup, frames: range.count)
        let mediaID = try workspace.contentHash(file)
        if Task.isCancelled { throw .blender(.cancelled) }  // the caller puts it in the project next
        let source = Source(id: "", mediaId: mediaID, path: relative, role: .broll, duration: info.duration, display: setup.size, fps: setup.fps,
                            hasAudio: false, blender: recipe)
        return Rendered(source: source, cached: cached, frames: count, seconds: Self.seconds(since: began), notes: notes)
    }

    /// Digest of everything that decides the picture: names the file, and the folder of its frames. Where the project and
    /// the model are does not count, so renders stay valid when the project is renamed.
    func hash(_ setup: Setup, recipe: BlenderRecipe, frames range: Range<Int>) throws(PipelineError) -> String {
        var identity = setup.job
        identity["copy"] = .string(setup.copy.content)
        identity["frames"] = .string("\(range.lowerBound)-\(range.upperBound)")
        if let script = recipe.script { identity["script"] = .string(try workspace.contentHash(url(script))) }
        return String(try BlenderWorkspace.digest(identity).prefix(12))
    }

    static func seconds(since start: ContinuousClock.Instant) -> Double {
        let d = (ContinuousClock.now - start).components
        return Double(d.seconds) + Double(d.attoseconds) / 1e18
    }

    /// Runs `shot.py` for the frames that are not there yet.
    private func makeFrames(_ setup: Setup, range: Range<Int>, step: Int, hash: String, progress: Progress?)
        async throws(PipelineError) -> (folder: URL, offset: Int, count: Int, notes: [String]) {
        let fm = FileManager.default, folder = workspace.frames.appendingPathComponent(hash, isDirectory: true)
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            throw .user("cannot create \(folder.path): \(error.localizedDescription)")
        }
        // A frame that was being written when a render stopped would be kept as it is.
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".png") {
            let png = folder.appendingPathComponent(name)
            if !BlenderEncoder.isComplete(png) { try? fm.removeItem(at: png) }
        }
        let wanted = BlenderEncoder.rendered(range, step: step)
        let have = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".png") }.count
        let missing = max(0, wanted.count - have)
        try workspace.checkSpace(for: missing * setup.size.width * setup.size.height * 2, what: "the frames")
        var job = setup.job
        job["frames"] = .string(folder.path)
        job["first"] = .int(Int64(range.lowerBound))
        job["last"] = .int(Int64(range.upperBound))
        progress?(.rendering, Double(have) / Double(wanted.count))
        let result = try await workspace.run(.shot, blend: setup.copy.file, job: job) { frame, _ in
            progress?(.rendering, Double(max(0, frame - range.lowerBound) / step + 1) / Double(wanted.count))
        }
        let offset = result["offset"]?.doubleValue.map(Int.init) ?? 0
        let bad = wanted.filter { !BlenderEncoder.isComplete(BlenderEncoder.file($0, in: folder, offset: offset)) }
        guard bad.isEmpty else { throw .blender(.frames("\(bad.count) of \(wanted.count) frames were not written (first: \(bad[0]))")) }
        return (folder, offset, missing, (result["notes"]?.arrayValue ?? []).compactMap(\.stringValue))
    }

    private func encode(_ folder: URL, offset: Int, setup: Setup, range: Range<Int>, step: Int, transparent: Bool, to file: URL,
                        progress: Progress?) async throws(PipelineError) {
        let fm = FileManager.default, media = projectDir.appendingPathComponent(Self.folder, isDirectory: true)
        guard fm.fileExists(atPath: projectDir.appendingPathComponent("project.json").path) else {
            throw .user("the project was moved or renamed while it was rendering; the frames are kept, so render again and it finishes from there")
        }
        do { try fm.createDirectory(at: media, withIntermediateDirectories: true) } catch {
            throw .user("cannot create \(Self.folder): \(error.localizedDescription)")
        }
        // Encoded next to the frames; it only appears in the project complete and checked.
        let partial = workspace.frames.appendingPathComponent(".\(UUID().uuidString).mov")
        defer { try? fm.removeItem(at: partial) }
        do {
            try await BlenderEncoder.encode(.init(frames: folder, offset: offset, range: range, step: step, width: setup.size.width,
                                                  height: setup.size.height, fps: setup.fps, transparent: transparent), to: partial) { progress?(.encoding, $0) }
        } catch { throw .blender(error) }
        _ = try await probe(partial, setup: setup, frames: range.count)
        do {
            if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
            try fm.moveItem(at: partial, to: file)
        } catch { throw .user("cannot save \(file.lastPathComponent): \(error.localizedDescription)") }
    }

    @discardableResult
    private func probe(_ file: URL, setup: Setup, frames: Int) async throws(PipelineError) -> MediaInfo {
        let info: MediaInfo
        do { info = try await MediaProbe.probe(file) } catch { throw .media(error) }
        let length = Double(frames) / setup.fps
        guard info.displaySize?.width == setup.size.width, info.displaySize?.height == setup.size.height,
              abs(info.duration - length) < 0.5 / setup.fps, abs((info.fps ?? 0) - setup.fps) < 0.05 else {
            throw .blender(.encode("the clip came out as \(Format.size(info.displaySize?.width, info.displaySize?.height)), "
                + "\(Format.number(info.duration, 2)) s at \(Format.number(info.fps ?? 0)) fps"))
        }
        return info
    }

    // MARK: - Paths

    func loadProject() throws(PipelineError) -> Project {
        let store = ProjectStore(directory: projectDir)
        return try wrapStore { () throws(StoreError) in try store.load() }
    }

    func url(_ path: String) -> URL { path.hasPrefix("/") ? URL(fileURLWithPath: path) : projectDir.appendingPathComponent(path) }

    /// Project-relative inside the project, so the project can move; absolute elsewhere.
    func portable(_ file: URL) -> String {
        let root = projectDir.resolvingSymlinksInPath().path + "/", path = file.resolvingSymlinksInPath().path
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : file.path
    }

    static func slug(_ name: String) -> String {
        let plain = name.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        // Cut first: a dash left at the end would be lost the next time, and the same shot would get another name.
        let joined = String(String(plain).split(separator: "-").joined(separator: "-").prefix(40))
        let name = joined.hasSuffix("-") ? String(joined.dropLast()) : joined
        return name.isEmpty ? "shot" : name
    }
}
