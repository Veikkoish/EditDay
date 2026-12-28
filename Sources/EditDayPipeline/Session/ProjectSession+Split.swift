import EditDayCore
import Foundation

extension ProjectSession {
    /// Shows an overlay in one part of the picture and the speaker in the other, for as long as it shows; `side` nil = on the whole
    /// picture again. A motion graphic must be rendered again afterwards: it is laid out for its part.
    @discardableResult
    public func setSplit(id: String, side: SplitSide?, settings: SplitSettings = SplitSettings(),
                         expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard settings.isValid else { throw .user(PictureLimits.split) }
        return try await edit(command: "split-screen", expected: expected) { project, _ throws(PipelineError) in
            let i = try Self.cutawayIndex(id, in: project)
            project.cutaways[i].setSplit(side, settings)
            return "\(project.cutaways[i].title): " + (side.map { $0.title(share: settings.share).lowercased() } ?? "whole picture")
        }
    }
}

extension AgentField {
    /// `placement`, `share` and `gap`: which part of the picture an overlay takes, the speaker keeps the rest.
    static func applySplit(_ fields: [AgentField], id: String, to clip: inout Cutaway) throws(PipelineError) {
        let own = fields.filter { ["placement", "share", "gap"].contains($0.key) }
        guard !own.isEmpty else { return }
        var side = clip.placement.side, settings = clip.split ?? SplitSettings()
        for field in own {
            switch field.key {
            case "share": settings.share = try field.number()
            case "gap": settings.gap = try field.number()
            default:
                side = SplitSide(rawValue: field.value.lowercased())
                guard side != nil || field.value.lowercased() == "full" else { throw .user("placement is full, top, bottom, left or right") }
            }
        }
        guard side != nil || own.allSatisfy({ $0.key == "placement" }) else {
            throw .user("\(id) covers the whole picture; share and gap need placement=top, bottom, left or right")
        }
        guard settings.isValid else { throw .user(PictureLimits.split) }
        clip.setSplit(side, settings)
    }
}

extension AgentEdits {
    /// Puts overlay `id` beside the speaker (`side` nil = on the whole picture again), and looks for the speaker's face where it is not
    /// known yet, to keep it in the other part.
    public func split(_ id: String, _ side: SplitSide?, share: Double? = nil, gap: Double? = nil,
                      progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> AgentEditResult {
        var fields = [try AgentField("placement=\(side?.rawValue ?? "full")")]
        if let share { fields.append(try AgentField("share=\(share)")) }
        if let gap { fields.append(try AgentField("gap=\(gap)")) }
        guard !id.hasPrefix("V1:") else { throw .user("name the overlay that shares the picture with the speaker, not a V1 clip") }
        return try await set(id, fields, findingFaces: progress)
    }

    /// After a change to an overlay in a split screen: looks for faces not looked for yet, and says why nothing may be split.
    func splitNotes(_ id: String, progress: (@Sendable (Double) -> Void)?) async throws(PipelineError) -> [String] {
        let content = try await open().content
        var notes: [String] = []
        do throws(PipelineError) { notes += try await FaceCache.ensure(content.inputs, progress: progress).map { "note: " + $0 } } catch {
            notes.append("note: \(error.message); the middle of the picture shows")
        }
        if content.duration > 0, content.timeline.split(at: content.editing.cutaways.first { $0.id == id }?.outputStart ?? -1) == nil {
            notes.append("note: \(id) is hidden or covered, so nothing is split now")
        }
        return notes
    }
}
