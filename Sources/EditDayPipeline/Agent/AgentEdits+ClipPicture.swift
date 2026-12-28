import EditDayCore
import Foundation

extension AgentField {
    /// What `eday set` takes for the picture of a V1 clip; those that overlays have too mean the same there.
    static let mainKeys = ["x", "y", "scale", "opacity", "fadeIn", "fadeOut", "rotation", "flipX", "flipY", "fit", "blur", "hidden"]
    /// Those only a V1 clip has.
    static let mainOnly: Set<String> = ["rotation", "flipX", "flipY", "fit", "blur"]

    /// `fields` as one change of V1 clip `id`, whose blur is `blur` now.
    static func pictureChange(_ fields: [AgentField], on id: String, blur: Double? = nil) throws(PipelineError) -> ClipPictureChange {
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
            case "fit": change.fits = try field.isOn()
            // `on` is the usual strength; a clip that has one keeps it.
            case "blur": change.blur = if let strength = Double(field.value) { strength } else { try field.isOn() ? blur ?? ClipBackdrop.defaultStrength : 0 }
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
        guard let cut = TimelineBuilder.effectiveCuts(opened.project).first(where: { $0.id == cutID }) else {
            throw .user("No clip \(id) on V1 (see eday timeline)")
        }
        let change = try AgentField.pictureChange(own, on: id, blur: cut.backdrop?.blur)
        guard change.applied(to: cut) != cut else { return same }
        let saved = if let hidden = change.hidden, own.count == 1 {
            try await opened.session.setOff([.picture(cutID)], off: hidden, name: id, expected: opened.base)
        } else { try await opened.session.setClipPicture(ids: [cutID], change, expected: opened.base) }
        var lines = ["set \(id) \(what) (v\(saved.version))"]
        if change.fadeIn != nil || change.fadeOut != nil, let note = await opened.session.content.timeline.fadeNote(cutID) { lines.append("note: " + note) }
        return AgentEditResult(version: saved.version, id: id, lines: lines)
    }
}

extension AgentEdits {
    /// Shows clips whole or filling the frame; `clips`: `V1:c3`…, empty = every clip on V1.
    public func fit(_ clips: [String], _ on: Bool, blur: Double? = nil) async throws(PipelineError) -> AgentEditResult {
        let ids = try Self.cuts(clips), opened = try await open()
        let made = try await opened.session.fitPictures(ids, on, blur: blur, expected: opened.base)
        var line = (on ? "all of the picture shows: " : "the picture fills the frame again: ") + Self.named(made.changed)
        if on, blur ?? 0 > 0 { line += ", with a blurred copy around it" }
        var lines = [line + " (v\(made.snapshot.version))"]
        if !made.same.isEmpty { lines.append("has the shape of the video already: " + Self.named(made.same)) }
        return AgentEditResult(version: made.snapshot.version, id: made.changed.count == 1 ? "V1:" + made.changed[0] : nil, lines: lines)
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
