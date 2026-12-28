import EditDayCore
import Foundation

extension AgentField {
    /// What `eday set` takes for the picture of a V1 clip; those that overlays have too mean the same there.
    static let mainKeys = ["x", "y", "scale", "opacity", "fadeIn", "fadeOut", "rotation", "flipX", "flipY", "hidden"]
    /// Those only a V1 clip has.
    static let mainOnly: Set<String> = ["rotation", "flipX", "flipY"]

    /// `fields` as one change of V1 clip `id`.
    static func pictureChange(_ fields: [AgentField], on id: String) throws(PipelineError) -> ClipPictureChange {
        guard Set(fields.map(\.key)).count == fields.count else { throw .user("a key is given twice") }
        var change = ClipPictureChange()
        for field in fields {
            switch field.key {
            case "x": change.x = try field.number()
            case "y": change.y = try field.number()
            case "scale": change.scale = try field.number()
            case "opacity": change.opacity = try field.number()
            case "fadeIn": change.fadeIn = try field.number()
            case "fadeOut": change.fadeOut = try field.number()
            case "rotation": change.rotation = try field.number()
            case "flipX": change.flipX = try field.isOn()
            case "flipY": change.flipY = try field.isOn()
            case "hidden": change.hidden = try field.isOn()
            default: throw .user("\(id) takes \(mainKeys.joined(separator: ", ")) or <mark>.<field>, not '\(field.key)' (its colors: eday grade; its zoom: eday punch)")
            }
        }
        return change
    }
}

extension AgentEdits {
    /// A V1 clip takes the keys of its picture, or the fields of its marks.
    func setClip(_ id: String, _ fields: [AgentField], _ opened: Opened) async throws(PipelineError) -> AgentEditResult {
        let what = fields.map { "\($0.key)=\($0.value)" }.joined(separator: " "), cutID = String(id.dropFirst(3))
        let same = AgentEditResult(version: opened.base.version, id: id, lines: ["\(id) already has those values; nothing changed"])
        guard !fields.isEmpty else { throw .user("nothing to change; give key=value") }
        let own = fields.filter { !$0.key.contains(".") }
        if own.isEmpty {
            let clip = try MarkClip.find(id, in: opened.content), before = clip.marks(in: opened.project)
            let marks = try AgentField.marks(fields, on: clip, before)
            guard marks != before else { return same }
            let saved = try await opened.session.setHighlights(id: id, highlights: marks, expected: opened.base)
            return AgentEditResult(version: saved.version, id: id, lines: ["set \(id) \(what) (v\(saved.version))"])
        }
        guard own.count == fields.count else { throw .user("change the picture and the marks of a V1 clip in separate commands") }
        let change = try AgentField.pictureChange(own, on: id)
        guard let cut = TimelineBuilder.effectiveCuts(opened.project).first(where: { $0.id == cutID }) else {
            throw .user("No clip \(id) on V1 (see eday timeline)")
        }
        guard change.applied(to: cut) != cut else { return same }
        let saved = if let hidden = change.hidden, own.count == 1 {
            try await opened.session.setOff([.picture(cutID)], off: hidden, name: id, expected: opened.base)
        } else { try await opened.session.setClipPicture(ids: [cutID], change, expected: opened.base) }
        var lines = ["set \(id) \(what) (v\(saved.version))"]
        if change.fadeIn != nil || change.fadeOut != nil, let note = await opened.session.content.timeline.fadeNote(cutID) { lines.append("note: " + note) }
        return AgentEditResult(version: saved.version, id: id, lines: lines)
    }
}

extension RenderTimeline {
    /// Said where a fade of a V1 clip is not drawn.
    func fadeNote(_ cutID: String) -> String? {
        let under = fadesUnderTransitions(cutID)
        let ends = [under.in ? "fade in" : nil, under.out ? "fade out" : nil].compactMap { $0 }
        return ends.isEmpty ? nil : "\(ends.joined(separator: " and ")) not drawn: there is a transition"
    }
}
