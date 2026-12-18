import EditDayCore
import Foundation

extension ProjectSession {
    @discardableResult
    public func applyPrecision(_ edit: PrecisionEdit, base: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await self.edit(command: "precision", expected: base) { project, content throws(PipelineError) in
            do {
                if try !PrecisionGroup.apply(edit, project: &project, timeline: content.timeline),
                   try !PrecisionPicture.apply(edit, project: &project) {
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
        case .delete(let target): "Deleted \(target.name)"
        case .deleteMany(let targets): "Deleted \(targets.count) items"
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
        }
    }
}
