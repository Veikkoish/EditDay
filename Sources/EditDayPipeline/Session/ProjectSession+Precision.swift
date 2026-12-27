import EditDayCore
import EditDayMedia
import Foundation

extension ProjectSession {
    @discardableResult
    public func applyPrecision(_ edit: PrecisionEdit, base: EditBase, ripple: PrecisionRipple = .standard) async throws(PipelineError) -> ProjectSnapshot {
        let transferSource: Source?
        if case .videoToPicture(let id, _) = edit {
            guard let video = content.timeline.cutaways.first(where: { $0.id == id }), video.kind == "video" else {
                throw .user("Video no longer available.")
            }
            if let source = snapshot.project.sources.first(where: { $0.path == video.asset }) {
                transferSource = source
            } else {
                let file = video.asset.hasPrefix("/") ? URL(fileURLWithPath: video.asset)
                    : directory.appendingPathComponent(video.asset)
                let info: MediaInfo
                do { info = try await MediaProbe.probe(file) } catch { throw .media(error) }
                guard info.hasVideo else { throw .user("Choose a video for V1.") }
                let hash = try await io.run { () throws(PipelineError) in
                    do throws(MediaError) { return try ContentHasher.sha256(file) } catch { throw .media(error) }
                }
                let ids = Set(snapshot.project.sources.map(\.id))
                var n = 1
                while ids.contains("v\(n)") { n += 1 }
                transferSource = Source(id: "v\(n)", mediaId: hash, path: video.asset, role: .broll,
                    rotation: info.rotation, duration: info.duration,
                    display: info.displaySize.map { PixelSize(width: $0.width, height: $0.height) },
                    fps: info.fps, hasAudio: info.hasAudio)
            }
        } else { transferSource = nil }
        return try await self.edit(command: "precision", expected: base) { project, content throws(PipelineError) in
            do {
                switch edit {
                case .movePicture(let id, let frame):
                    try PrecisionPicture.move(id, frame: frame, project: &project, timeline: content.timeline)
                    return edit.activity
                case .pictureToVideo(let id, let frame, let lane):
                    try PrecisionPicture.toVideo(id, frame: frame, lane: lane, project: &project, timeline: content.timeline)
                    return edit.activity
                case .videoToPicture(let id, let frame):
                    guard let transferSource else { throw PipelineError.user("Video no longer available.") }
                    try PrecisionPicture.fromVideo(id, frame: frame, source: transferSource,
                                                   project: &project, timeline: content.timeline)
                    return edit.activity
                default: break
                }
                if try !PrecisionGroup.apply(edit, project: &project, timeline: content.timeline, ripple: ripple),
                   try !PrecisionPicture.apply(edit, project: &project, timeline: content.timeline, ripple: ripple) {
                    try PrecisionOverlay.apply(edit, project: &project, timeline: content.timeline)
                }
                return edit.activity
            } catch {
                throw .user(error.localizedDescription)
            }
        }
    }
}

private extension PrecisionEdit {
    var activity: String {
        switch self {
        case .joinPictures(let ids): "Joined \(ids.count) picture clips"
        case .split(let target, let frame): "Split \(target.name) at frame \(frame)"
        case .trim(let target, let edge, let frame):
            "Trimmed \(target.name) \(edge == .start ? "start" : "end") to frame \(frame)"
        case .moveGraphic(_, let frame, let lane): "Moved graphic to G\(lane + 1) at frame \(frame)"
        case .movePicture(_, let frame): "Moved picture to frame \(frame)"
        case .pictureToVideo(_, let frame, _): "Moved picture to video track at frame \(frame)"
        case .videoToPicture(_, let frame): "Moved video to V1 at frame \(frame)"
        case .delete(let target): "Deleted \(target.name)"
        case .deleteMany(let targets): "Deleted \(counted(targets.count, "item"))"
        case .moveMany(let targets, _): "Moved \(counted(targets.count, "item"))"
        case .duplicateGraphic(_, let frame): "Duplicated graphic at frame \(frame)"
        }
    }
}

private extension PrecisionTarget {
    var name: String {
        switch self {
        case .picture: "picture"
        case .graphic: "graphic"
        case .caption: "caption"
        case .audio: "audio"
        }
    }
}
