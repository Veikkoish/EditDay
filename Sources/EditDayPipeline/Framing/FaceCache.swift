import EditDayCore
import EditDayMedia
import EditDayVision
import Foundation
import Synchronization

/// Where the faces are in the project's files, `derived/faces/<file key>-v1.json`: measured once per file and thrown away
/// without loss, like `StabilizationCache`. Preview and stills use what exists; the app, `eday` and an export measure the rest.
public enum FaceCache {
    public static let folder = "derived/faces"
    /// Raise when the measuring changes, so old measurements are not used.
    static let version = 1
    /// Tests put a stand-in here: Vision finds no faces in drawn pictures.
    @TaskLocal static var finder = FaceFinder()

    private static let jobs = SharedJobs<FaceTrack, VisionError>()
    private static let tracks = Mutex<[URL: FaceTrack]>([:])

    private struct PathKey: Equatable { let url: URL, steady: Stabilization?, aspect: Double, orientation: ClipOrientation }
    private static let paths = Mutex<[(key: PathKey, path: FacePath?)]>([])

    static func location(_ file: URL, projectDir: URL) -> URL? {
        guard !RenderInputs.isOutside(asset: folder, projectDir: projectDir) else { return nil }
        return StabilizationCache.key(file).map { projectDir.appendingPathComponent("\(folder)/\($0)-v\(version).json") }
    }

    /// The measurement of `file`, if there is one. Reads the disk the first time.
    public static func track(of file: URL, projectDir: URL) -> FaceTrack? {
        guard let url = location(file, projectDir: projectDir) else { return nil }
        if let known = tracks.withLock({ $0[url] }), FileManager.default.fileExists(atPath: url.path) { return known }
        guard let data = try? Data(contentsOf: url), let track = try? JSONDecoder().decode(FaceTrack.self, from: data), track.isValid else { return nil }
        tracks.withLock { $0[url] = track }
        paths.withLock { $0.removeAll { $0.key.url == url } }
        return track
    }

    /// The measurement of `file`, made now if it is missing.
    public static func measure(_ file: URL, projectDir: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> FaceTrack {
        if let known = track(of: file, projectDir: projectDir) { return known }
        try MotionPipeline.prepareFolder(projectDir: projectDir, subfolder: folder)
        guard let url = location(file, projectDir: projectDir) else { throw .user("Cannot read \(file.lastPathComponent).") }
        let finder = finder
        do {
            let track = try await jobs.run(url, cancelled: .failed(message: "cancelled"), progress: progress) { report in
                do throws(VisionError) {
                    let found = try await finder.analyze(url: file, progress: report)
                    // Used as it is stored, so the picture is the same after a restart.
                    guard let data = try? JSONEncoder().encode(found), let track = try? JSONDecoder().decode(FaceTrack.self, from: data), track.isValid,
                          (try? data.write(to: url, options: .atomic)) != nil else { return .failure(.failed(message: "cannot write \(folder)")) }
                    return .success(track)
                } catch { return .failure(error) }
            }
            if Task.isCancelled { throw PipelineError.render(.cancelled) }
            return track
        } catch let error as PipelineError { throw error } catch {
            if Task.isCancelled { throw .render(.cancelled) }
            throw .user("Could not look for faces in \(file.lastPathComponent): \(error.localizedDescription)")
        }
    }

    // MARK: - Timeline

    /// The original of a source, never a preview proxy: both show the same picture.
    static func file(_ sourceID: String, _ inputs: RenderInputs) -> URL? {
        guard let dir = inputs.projectDir else { return nil }
        return inputs.project.sources.first { $0.id == sourceID }.map { dir.appendingPathComponent($0.path) }
    }

    /// The files whose clips are to keep the face in the frame.
    public static func files(_ inputs: RenderInputs) -> [URL] {
        var out: [URL] = []
        for s in inputs.timeline.segments where s.followsFace == true || !splits(of: s, inputs).isEmpty {
            if let file = file(s.sourceId, inputs), !out.contains(file) { out.append(file) }
        }
        return out
    }

    /// The split screens a clip is seen in, where the face is kept in the speaker's part without being asked to. A fitted clip shows whole.
    private static func splits(of s: RenderTimeline.Segment, _ inputs: RenderInputs) -> [SplitLayout] {
        s.fits || s.hidden == true ? [] : inputs.timeline.splits(from: s.outputStart, to: s.outputEnd)
    }

    /// Whether a clip is to follow a face but cannot yet.
    public static func isMissing(_ inputs: RenderInputs) -> Bool {
        guard let dir = inputs.projectDir else { return false }
        return files(inputs).contains { FileManager.default.fileExists(atPath: $0.path) && track(of: $0, projectDir: dir) == nil }
    }

    /// How each following cut is framed, and each cut inside its split screens (`FacePath.key`), for what has been measured. Reads files the first time: not for the main thread.
    public static func existing(_ inputs: RenderInputs) -> [String: FacePath] {
        guard inputs.projectDir != nil else { return [:] }
        var out: [String: FacePath] = [:]
        for s in inputs.timeline.segments {
            guard let id = s.cutID else { continue }
            if s.followsFace == true, let path = path(of: s, inputs) { out[id] = path }
            for split in splits(of: s, inputs) {
                let aspect = split.speakerAspect(width: inputs.timeline.width, height: inputs.timeline.height)
                if let path = path(of: s, inputs, frameAspect: aspect) { out[FacePath.key(cut: id, in: split)] = path }
            }
        }
        return out
    }

    /// `existing`, off the main thread.
    static func load(_ inputs: RenderInputs) async -> [String: FacePath] {
        guard !files(inputs).isEmpty else { return [:] }
        return await Task.detached { existing(inputs) }.value
    }

    /// Nil when the file is not measured, or shows no face.
    static func path(of segment: RenderTimeline.Segment, _ inputs: RenderInputs, frameAspect: Double? = nil) -> FacePath? {
        guard let dir = inputs.projectDir, let file = file(segment.sourceId, inputs), let url = location(file, projectDir: dir),
              let track = track(of: file, projectDir: dir) else { return nil }
        let steady = segment.stabilize.flatMap { StabilizationCache.path(file, $0, projectDir: dir) }
        let key = PathKey(url: url, steady: steady == nil ? nil : segment.stabilize,
                          aspect: frameAspect ?? Double(inputs.timeline.width) / Double(max(1, inputs.timeline.height)),
                          orientation: segment.orientation ?? ClipOrientation())
        if let known = paths.withLock({ $0.last { $0.key == key } }) { return known.path }
        let path = FacePath(track, frameAspect: key.aspect, steady: steady, orientation: key.orientation)
        paths.withLock {
            $0.append((key, path))
            if $0.count > 48 { $0.removeFirst($0.count - 48) }
        }
        return path
    }

    /// Measures what the timeline needs, file by file. Notes name files without a face. A file that cannot be read ends it, or with
    /// `pastFailures` is reported after the others are done.
    @discardableResult
    public static func ensure(_ inputs: RenderInputs, pastFailures: Bool = false,
                              progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> [String] {
        guard let dir = inputs.projectDir else { return [] }
        let files = files(inputs).filter { FileManager.default.fileExists(atPath: $0.path) }
        var notes: [String] = [], failure: PipelineError?
        for (n, file) in files.enumerated() {
            let count = Double(files.count)
            do throws(PipelineError) {
                let track = try await measure(file, projectDir: dir) { progress?((Double(n) + $0) / count) }
                if track.speaker.isEmpty { notes.append("no face was found in \(file.lastPathComponent); its clips show the middle") }
            } catch {
                guard pastFailures, !Task.isCancelled else { throw error }
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
        return notes
    }
}
