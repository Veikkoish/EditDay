import EditDayCore
import EditDayMedia
import Foundation

extension ProjectSession {
    /// Import and insert in one project mutation, so one Undo restores the previous timeline and sources.
    @discardableResult
    public func insertPicture(file: URL, at time: Double,
                              expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard time.isFinite else { throw .user("Drop at a valid timeline position.") }
        let info: MediaInfo
        do { info = try await MediaProbe.probe(file) } catch { throw .media(error) }
        guard info.hasVideo, info.duration.isFinite, info.duration > 0 else { throw .user("Choose a video clip for V1.") }
        let dir = directory
        let hash = try await io.run { () throws(PipelineError) in
            do throws(MediaError) { return try ContentHasher.sha256(file) } catch { throw .media(error) }
        }
        let existing = snapshot.project.sources.first { $0.mediaId == hash }
        let relative: String
        if let existing, FileManager.default.fileExists(atPath:
            existing.path.hasPrefix("/") ? existing.path : dir.appendingPathComponent(existing.path).path) {
            relative = existing.path
        } else {
            relative = try await io.run { () throws(PipelineError) in
                try CutawayEdit(paths: EditDayPaths()).importAsset(file, kind: "video", projectDir: dir).relative
            }
        }
        return try await edit(command: "picture-insert", expected: expected) { project, _ throws(PipelineError) in
            let source: Source
            if let existing = project.sources.first(where: { $0.mediaId == hash }) {
                var linked = existing
                linked.path = relative
                source = linked
                if let i = project.sources.firstIndex(where: { $0.id == existing.id }) { project.sources[i] = linked }
            } else {
                let ids = Set(project.sources.map(\.id))
                var n = 1
                while ids.contains("v\(n)") { n += 1 }
                source = Source(id: "v\(n)", mediaId: hash, path: relative, role: .broll,
                                rotation: info.rotation, duration: info.duration,
                                display: info.displaySize.map { PixelSize(width: $0.width, height: $0.height) },
                                fps: info.fps, hasAudio: info.hasAudio)
            }
            do { try PrecisionPicture.insert(source, into: &project, at: time) }
            catch { throw .user(error.localizedDescription) }
            return "Inserted \(file.lastPathComponent) on V1 at \(String(format: "%.2f", time)) s"
        }
    }
}
