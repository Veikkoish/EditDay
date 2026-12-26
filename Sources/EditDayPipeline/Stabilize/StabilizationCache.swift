import CryptoKit
import EditDayCore
import EditDayMedia
import EditDayVision
import Foundation
import Synchronization

/// Camera movement of the project's files, `derived/stabilization/<file key>-v1.json`: measured once per file and thrown away
/// without loss. Preview and stills use what exists; the app, the command line and an export measure what is missing.
public enum StabilizationCache {
    public static let folder = "derived/stabilization"
    /// Raise when the measuring changes, so old measurements are not used.
    static let version = 1

    static let jobs = SharedJobs<CameraMotion, VisionError>()

    // MARK: - Files

    /// Recognises a file wherever it lies: its length and its first and last megabyte.
    static func key(_ file: URL) -> String? {
        guard let identity = ContentHashCache.fileIdentity(file) else { return nil }
        if let known = keys.withLock({ $0[identity] }) { return known }
        guard let handle = try? FileHandle(forReadingFrom: file.resolvingSymlinksInPath()) else { return nil }
        defer { try? handle.close() }
        let part = 1 << 20
        guard let length = try? handle.seekToEnd() else { return nil }
        var hash = SHA256()
        hash.update(data: Data("\(length)|".utf8))
        for start in Set([0, length > UInt64(part) ? length - UInt64(part) : 0]).sorted() {
            guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.read(upToCount: part) else { return nil }
            hash.update(data: data)
        }
        let key = hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
        keys.withLock { $0[identity] = key }
        return key
    }

    private static let keys = Mutex<[String: String]>([:])

    static func location(_ file: URL, projectDir: URL) -> URL? {
        guard !RenderInputs.isOutside(asset: folder, projectDir: projectDir) else { return nil }
        return key(file).map { projectDir.appendingPathComponent("\(folder)/\($0)-v\(version).json") }
    }

    /// The measurement of `file`, if there is one.
    public static func motion(of file: URL, projectDir: URL) -> CameraMotion? {
        guard let url = location(file, projectDir: projectDir) else { return nil }
        if let known = motions.withLock({ $0[url] }), FileManager.default.fileExists(atPath: url.path) { return known }
        guard let data = try? Data(contentsOf: url), let motion = try? JSONDecoder().decode(CameraMotion.self, from: data),
              motion.isValid else { return nil }
        motions.withLock { $0[url] = motion }
        return motion
    }

    private static let motions = Mutex<[URL: CameraMotion]>([:])

    /// The measurement of `file`, made now if it is missing.
    public static func measure(_ file: URL, projectDir: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> CameraMotion {
        if let known = motion(of: file, projectDir: projectDir) { return known }
        try MotionPipeline.prepareFolder(projectDir: projectDir, subfolder: folder)
        guard let url = location(file, projectDir: projectDir) else { throw .user("Cannot read \(file.lastPathComponent).") }
        do {
            let motion = try await jobs.run(url, cancelled: .failed(message: "cancelled"), progress: progress) { report in
                do throws(VisionError) {
                    let motion = try await MotionAnalyzer().analyze(url: file, progress: report)
                    // Used as it is stored, so the picture is the same after a restart.
                    guard let data = try? JSONEncoder().encode(motion), (try? data.write(to: url, options: .atomic)) != nil,
                          let motion = try? JSONDecoder().decode(CameraMotion.self, from: data) else {
                        return .failure(.failed(message: "cannot write \(folder)"))
                    }
                    return .success(motion)
                } catch { return .failure(error) }
            }
            if Task.isCancelled { throw PipelineError.render(.cancelled) }
            return motion
        } catch let error as PipelineError { throw error } catch {
            if Task.isCancelled { throw .render(.cancelled) }
            throw .user("Could not measure how the camera moves in \(file.lastPathComponent): \(error.localizedDescription)")
        }
    }

    // MARK: - Timeline

    struct Wanted {
        enum Clip { case cut(String), cutaway(String) }
        let clip: Clip
        /// The original, never a preview proxy: both show the same picture.
        let file: URL
        let setting: Stabilization
    }

    static func wanted(_ inputs: RenderInputs, timeline: RenderTimeline? = nil) -> [Wanted] {
        let timeline = timeline ?? inputs.timeline
        // From the project: `inputs.sources` may point at proxies.
        return timeline.segments.compactMap { s in
            guard let id = s.cutID, let setting = s.stabilize, let dir = inputs.projectDir,
                  let source = inputs.project.sources.first(where: { $0.id == s.sourceId }) else { return nil }
            let file = dir.appendingPathComponent(source.path)
            return Wanted(clip: .cut(id), file: file, setting: setting)
        } + timeline.cutaways.compactMap { c in
            guard let setting = c.stabilize, let file = inputs.cutawayAssets[c.id] else { return nil }
            return Wanted(clip: .cutaway(c.id), file: file, setting: setting)
        }
    }

    /// Whether a clip is set to be steadied but cannot be yet.
    public static func isMissing(_ inputs: RenderInputs) -> Bool {
        guard let dir = inputs.projectDir else { return false }
        return Set(wanted(inputs).map(\.file)).contains { FileManager.default.fileExists(atPath: $0.path) && motion(of: $0, projectDir: dir) == nil }
    }

    /// Paths for what has been measured, of `inputs` or a variant of its timeline. Reads files the first time: not for the
    /// main thread.
    public static func existing(_ inputs: RenderInputs, timeline: RenderTimeline? = nil) -> SteadySet {
        var out = SteadySet()
        guard let dir = inputs.projectDir else { return out }
        for w in wanted(inputs, timeline: timeline) {
            guard let path = path(w.file, w.setting, projectDir: dir) else { continue }
            switch w.clip {
            case .cut(let id): out[cut: id] = path
            case .cutaway(let id): out[cutaway: id] = path
            }
        }
        return out
    }

    /// Nil when it is not measured, or nothing in the picture could be followed.
    public static func path(_ file: URL, _ setting: Stabilization, projectDir: URL) -> SteadyPath? {
        guard let url = location(file, projectDir: projectDir), let motion = motion(of: file, projectDir: projectDir),
              motion.followed >= CameraMotion.leastFollowed else { return nil }
        if let known = paths.withLock({ $0.last { $0.url == url && $0.setting == setting } }) { return known.path }
        let path = SteadyPath(motion, setting)
        paths.withLock {
            $0.append((url, setting, path))
            if $0.count > 48 { $0.removeFirst($0.count - 48) }
        }
        return path
    }

    private static let paths = Mutex<[(url: URL, setting: Stabilization, path: SteadyPath)]>([])

    /// The files the timeline wants steadied.
    public static func files(_ inputs: RenderInputs) -> Set<URL> { Set(wanted(inputs).map(\.file)) }

    /// Measures what the timeline needs, file by file. Notes name clips that stay as recorded. A file that fails ends it, or
    /// with `pastFailures` is reported after the others are done.
    @discardableResult
    public static func ensure(_ inputs: RenderInputs, pastFailures: Bool = false, progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> [String] {
        guard let dir = inputs.projectDir else { return [] }
        var files: [URL] = []
        for w in wanted(inputs) where !files.contains(w.file) && FileManager.default.fileExists(atPath: w.file.path) { files.append(w.file) }
        var notes: [String] = [], failure: PipelineError?
        for (n, file) in files.enumerated() {
            let count = Double(files.count)
            let motion: CameraMotion
            do throws(PipelineError) {
                motion = try await measure(file, projectDir: dir) { progress?((Double(n) + $0) / count) }
            } catch {
                guard pastFailures, !Task.isCancelled else { throw error }
                failure = failure ?? error
                continue
            }
            if motion.followed < CameraMotion.leastFollowed {
                notes.append("\(file.lastPathComponent) is not stabilized: too little in the picture to go by")
            }
        }
        if let failure { throw failure }
        return notes
    }
}
