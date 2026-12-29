import CryptoKit
import EditDayCore
import EditDayMedia
import EditDayServices
import Foundation

/// The file a publish would upload: the recorded final render of the project as it is on disk now.
struct RenderSource: Sendable {
    var file: URL
    var projectId: String
    var version: Int
    /// Seconds, as recorded by the export.
    var duration: Double

    var credits: [String] = []

    func credited(_ text: String) -> String {
        let lines = Set(text.components(separatedBy: .newlines))
        let missing = credits.filter { !lines.contains($0) }
        return ([text] + missing).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Only `derived/render.json` counts; there is no filename fallback.
    static func resolve(projectDir: URL, platform: String? = nil) throws(PublishError) -> RenderSource {
        let project: Project
        do { project = try ProjectStore(directory: projectDir).load() } catch {
            throw .invalid(PipelineError.store(error).message)
        }
        let url = projectDir.appendingPathComponent(RenderProject.recordFile)
        guard let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(RenderRecord.self, from: data),
              record.preset == "final", !record.preview, record.matches(project, projectDir: projectDir),
              (record.trackSignature ?? "") == EditorTrackState.load(directory: projectDir).renderSignature,
              FileManager.default.fileExists(atPath: record.report.file.path) else {
            throw .invalid(only4K(of: project, projectDir: projectDir)
                ? "Only a 4K file of v\(project.version) is exported. Publishing uploads the usual size: export that too."
                : "No final render of v\(project.version). Render first.")
        }
        if let identity = record.fileIdentity {
            guard ContentHashCache.fileIdentity(record.report.file) == identity else {
                throw .invalid("The render file changed after it was verified. Render again.")
            }
        } else if FileManager.default.fileExists(atPath: projectDir.appendingPathComponent("derived/editor-tracks.json").path) {
            // Legacy renders did not record hidden/muted state. Its past settings cannot be reconstructed.
            throw .invalid("This older render has no track-settings verification. Render again.")
        }
        let audio = project.audioMix
        if let platform, record.platform != platform {
            // Legacy general exports can only be reused when no platform restrictions exist.
            guard record.platform == nil, audio?.tracks.contains(where: {
                $0.platforms != nil || $0.licensedPlatforms != nil
            }) != true else { throw .invalid("Render the " + platform + " audio mix first.") }
        }
        return RenderSource(file: record.report.file.standardizedFileURL, projectId: project.id, version: project.version,
                            duration: record.report.duration, credits: audio?.forPlatform(platform).credits ?? [])
    }

    /// Whether this version was exported, but larger than what is uploaded.
    private static func only4K(of project: Project, projectDir: URL) -> Bool {
        let usual = RenderProject.outputURL(project: project, preview: false, projectDir: projectDir)
        let large = usual.deletingPathExtension().lastPathComponent + "-\(ExportSize.uhd.rawValue)"
        let files = (try? FileManager.default.contentsOfDirectory(atPath: usual.deletingLastPathComponent().path)) ?? []
        return files.contains { $0 == large + ".mp4" || $0.hasPrefix(large + "-") && $0.hasSuffix(".mp4") }
    }

    static func open(_ file: URL) throws(PublishError) -> FileHandle {
        guard let handle = try? FileHandle(forReadingFrom: file) else { throw .invalid("cannot read the render \(file.path)") }
        return handle
    }

    static func fingerprint(_ file: URL) throws(PublishError) -> RenderFingerprint {
        let handle = try open(file)
        defer { try? handle.close() }
        return try fingerprint(handle, path: file.path)
    }

    /// Path + size + mtime + streamed SHA-256, all from the open file. Blocking; call off the main actor.
    static func fingerprint(_ handle: FileHandle, path: String) throws(PublishError) -> RenderFingerprint {
        do {
            let stamp = try FileStamp(handle: handle)
            try handle.seek(toOffset: 0)
            var hasher = SHA256()
            var more = true
            while more {
                if Task.isCancelled { throw PublishError.cancelled }
                more = try autoreleasepool {
                    guard let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }
                    hasher.update(data: chunk)
                    return true
                }
            }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            return RenderFingerprint(path: path, size: stamp.size, mtime: stamp.mtime, sha256: digest)
        } catch let error as PublishError {
            throw error
        } catch {
            throw .invalid("cannot read the render \(path)")
        }
    }
}
