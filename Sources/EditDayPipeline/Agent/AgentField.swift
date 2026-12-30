import EditDayCore
import Foundation

/// One `key=value` of `eday set`. Keys: `name`, `start`, `end`, `duration`, `in`, `lane`, `x`, `y`, `scale`, `opacity`,
/// `fadeIn`, `fadeOut`, `animateIn`, `animateOut`, `hidden`, `sound`, `backdrop`, `placement`, `share`, `gap`, `values.<setting>`, and `<mark>.<field>` (`marks.<field>` = every mark).
/// Times are timeline seconds.
public struct AgentField: Sendable, Equatable {
    public var key: String
    public var value: String

    public init(_ text: String) throws(PipelineError) {
        guard let split = text.firstIndex(of: "="), split != text.startIndex else {
            throw .user("'\(text)' must look like key=value")
        }
        key = String(text[..<split])
        value = String(text[text.index(after: split)...])
    }

    static func flag(_ text: String) -> Bool? {
        switch text.lowercased() {
        case "on", "true", "yes", "1": true
        case "off", "false", "no", "0": false
        default: nil
        }
    }

    static let clipKeys = ["name", "start", "end", "duration", "in", "lane", "x", "y", "scale", "opacity", "rotation",
                           "fadeIn", "fadeOut", "animateIn", "animateOut", "hidden", "sound", "backdrop", "placement", "share", "gap"]
    private static let timing: Set<String> = ["start", "end", "duration", "in"]
    private static let markTiming: Set<String> = ["start", "until"]

    func number() throws(PipelineError) -> Double {
        guard let number = Double(value), number.isFinite else { throw .user("\(key) must be a number") }
        return number
    }

    func isOn() throws(PipelineError) -> Bool {
        guard let on = Self.flag(value) else { throw .user("\(key) must be on or off") }
        return on
    }

    /// Applies every change to overlay `id`, or throws and leaves `project` for the caller to drop.
    static func apply(_ fields: [AgentField], to id: String, project: inout Project, content: SessionContent,
                      projectDir: URL) throws(PipelineError) {
        let index = try ProjectSession.cutawayIndex(id, in: project)
        guard !fields.isEmpty else { throw .user("nothing to change; give key=value") }
        guard Set(fields.map(\.key)).count == fields.count else { throw .user("a key is given twice") }
        let clipFields = fields.filter { !$0.key.contains(".") }
        let dotted = fields.compactMap { field -> (scope: String, name: String, field: AgentField)? in
            guard let dot = field.key.firstIndex(of: ".") else { return nil }
            return (String(field.key[..<dot]), String(field.key[field.key.index(after: dot)...]), field)
        }
        let marks = dotted.filter { $0.scope != "values" }
        guard !(clipFields.contains { timing.contains($0.key) } && marks.contains { markTiming.contains($0.name) }) else {
            throw .user("change the clip's timing and a mark's timing in separate commands")
        }
        // Marks first: their times are read against the clip as it is on the timeline now.
        if !marks.isEmpty {
            guard project.cutaways[index].kind == .photo || project.cutaways[index].kind == .video else {
                throw .user("\(id) is a graphic, not a picture with marks; its own settings are values.<setting>")
            }
            project.cutaways[index].highlights = try Self.marks(marks.map(\.field), on: MarkClip.find(id, in: content),
                                                                project.cutaways[index].highlights ?? [])
        }
        try applyClip(clipFields, id: id, index: index, project: &project, content: content)
        let values = dotted.filter { $0.scope == "values" }
        guard !values.isEmpty else { return }
        guard project.cutaways[index].kind == .motion else { throw .user("\(id) is not a motion graphic; it has no values") }
        let schema = try MotionSettings.schema(params: project.cutaways[index].params, projectDir: projectDir)
        var params = project.cutaways[index].params?.objectValue ?? [:]
        var own = params["values"]?.objectValue ?? [:]
        for (_, name, field) in values {
            // An empty value goes back to the default.
            own[name] = field.value.isEmpty ? nil : try MotionSettings.parse(field.value, name: name, schema: schema)
        }
        if let schema {
            // Only what changes now: an older project may hold more than the graphic shows.
            let changed = own.filter { key, _ in values.contains { $0.name == key } }
            let problems = MotionSettings.problems(.object(own), schema: schema) + MotionSettings.unusable(.object(changed), schema: schema)
            guard problems.isEmpty else { throw .user(problems.prefix(5).joined(separator: "; ")) }
        }
        params["values"] = .object(own)
        project.cutaways[index].params = .object(params)
    }

    /// `list` with `fields` (`h2.width=…`, `marks.color=…`) applied.
    static func marks(_ fields: [AgentField], on clip: MarkClip, _ marks: [PictureHighlight]) throws(PipelineError) -> [PictureHighlight] {
        guard !fields.isEmpty else { throw .user("nothing to change; give key=value") }
        guard Set(fields.map(\.key)).count == fields.count else { throw .user("a key is given twice") }
        var list = marks
        for field in fields {
            guard let dot = field.key.firstIndex(of: "."), !field.key.hasPrefix("values.") else {
                throw .user("\(clip.id) takes <mark>.<field> here (its colors: eday grade)")
            }
            let scope = String(field.key[..<dot]), name = String(field.key[field.key.index(after: dot)...])
            let targets = list.indices.filter { scope == "marks" || list[$0].id == scope }
            guard !targets.isEmpty else {
                throw .user("no mark '\(scope)' on \(clip.id)" + (list.isEmpty ? " (it has none)" : " (marks: \(list.map(\.id).joined(separator: ", ")))"))
            }
            for i in targets { try field.change(&list[i], name, clip: clip) }
        }
        if let bad = list.first(where: { !$0.isValid }) { throw .user("mark \(bad.id): value out of range") }
        return list
    }

    private static func applyClip(_ fields: [AgentField], id: String, index: Int, project: inout Project,
                                  content: SessionContent) throws(PipelineError) {
        var start: Double?, end: Double?, duration: Double?, mediaIn: Double?, lane: Int?
        var transform = project.cutaways[index].transform ?? OverlayTransform()
        var fades = project.cutaways[index].fades ?? ClipFades()
        try applySplit(fields, id: id, to: &project.cutaways[index])
        if fields.contains(where: { $0.key == "placement" }) { transform = project.cutaways[index].transform ?? OverlayTransform() }
        let before = (transform, fades)
        for field in fields {
            switch field.key {
            case "placement", "share", "gap": break
            case "name": project.cutaways[index].name = Cutaway.cleanName(field.value)
            case "start": start = try field.number()
            case "end": end = try field.number()
            case "duration": duration = try field.number()
            case "in": mediaIn = try field.number()
            case "lane":
                guard let named = Cutaway.lane(named: field.value) else { throw .user("lane must be G1, G2 or V2…V9") }
                lane = named
            case "x": transform.x = try field.number()
            case "y": transform.y = try field.number()
            case "scale": transform.scale = try field.number()
            case "opacity": transform.opacity = try field.number()
            case "rotation": transform.rotation = try field.number()
            case "fadeIn": fades.fadeIn = try field.number()
            case "fadeOut": fades.fadeOut = try field.number()
            case "animateIn", "animateOut":
                let end = field.key == "animateIn" ? OverlayEnd.in : .out, old = project.cutaways[index][animation: end]
                if ["none", "off", ""].contains(field.value.lowercased()) {
                    project.cutaways[index][animation: end] = nil
                    TextCard.setPlain(&project.cutaways[index], end)
                } else {
                    let next = try OverlayAnimationChange(words: field.value, key: field.key, old: old).applied(to: old)
                    try OverlayAnimationChange.check(next, end, on: project.cutaways[index])
                    project.cutaways[index][animation: end] = next
                }
            case "hidden": project.cutaways[index].hidden = try field.isOn() ? true : nil
            case "sound":
                guard let on = flag(field.value) else { throw .user("sound must be on or off") }
                guard project.cutaways[index].kind == .video, (lane ?? project.cutaways[index].lane) < 0 else {
                    throw .user("sound works on video clips on V2 and above")
                }
                project.cutaways[index].includeAudio = on
            case "backdrop":
                guard project.cutaways[index].kind == .motion, ["scrim", "solid", "none"].contains(field.value) else {
                    throw .user("backdrop is scrim, solid or none, on motion graphics only")
                }
                var params = project.cutaways[index].params?.objectValue ?? [:]
                params["backdrop"] = .string(field.value)
                project.cutaways[index].params = .object(params)
            case let key where mainOnly.contains(key):
                throw .user("\(key) works on V1 clips only; an overlay has rotation")
            default: throw .user("unknown key '\(field.key)' (keys: \(clipKeys.joined(separator: ", ")), values.<setting>, <mark>.<field>)")
            }
        }
        if transform != before.0 {
            guard transform.isValid else { throw .user(PictureLimits.transform) }
            guard project.cutaways[index].transformKeyframes?.isEmpty != false else {
                throw .user("\(id) is animated; change it with eday keyframes")
            }
            project.cutaways[index].transform = transform.isIdentity ? nil : transform
        }
        if fades != before.1 {
            guard fades.isValid else { throw .user(PictureLimits.fades) }
            project.cutaways[index].fades = fades.fadeIn == 0 && fades.fadeOut == 0 ? nil : fades
        }
        if let end {
            guard duration == nil else { throw .user("give end or duration, not both") }
            guard let from = start ?? content.editing.cutaways.first(where: { $0.id == id })?.outputStart, end > from else {
                throw .user("end must be after the start")
            }
            duration = end - from
        }
        if start != nil || duration != nil || mediaIn != nil || lane != nil {
            try ProjectSession.place(id: id, start: start, duration: duration, mediaIn: mediaIn, lane: lane,
                                     project: &project, content: content)
        }
    }

    private func change(_ mark: inout PictureHighlight, _ name: String, clip: MarkClip) throws(PipelineError) {
        if ["x", "y", "w", "h"].contains(name), mark.path != nil || mark.points != nil {
            throw .user("\(mark.id) has its own outline; make it tighter or bigger with \(mark.id).grow=1.2, or point at it again with eday mask fix")
        }
        switch name {
        case "width": mark.width = try number()
        case "color": mark.color = value
        case "shape":
            guard let shape = PictureHighlight.Shape(rawValue: value) else {
                throw .user("shape is ellipse, box, underline or spotlight")
            }
            mark.shape = shape
        case "x": mark.rect.x = try number()
        case "y": mark.rect.y = try number()
        case "w": mark.rect.width = try number()
        case "h": mark.rect.height = try number()
        case "name": mark.name = Cutaway.cleanName(value)
        case "grow": mark.grow = try number()
        case "soft": mark.soft = try number()
        case "dim": mark.dim = try number()
        case "round":
            guard let on = Self.flag(value) else { throw .user("round must be on or off") }
            mark.round = on ? true : nil
        case "draw": mark.draw = try number()
        case "start": mark.start = try clip.local(number())
        case "until": mark.end = value.isEmpty || value == "none" ? nil : try clip.local(number())
        default: throw .user("unknown mark field '\(name)' (name, width, color, shape, grow, soft, dim, round, x, y, w, h, draw, start, until)")
        }
    }
}

/// Timeline seconds ↔ an overlay's own seconds.
enum AgentTime {
    static func overlay(_ id: String, _ content: SessionContent) throws(PipelineError) -> RenderTimeline.Cutaway {
        guard let clip = content.editing.cutaways.first(where: { $0.id == id }) else { throw .user("No overlay on the timeline with id " + id) }
        return clip
    }

    /// Up to a frame outside the clip is pulled in; more is an error.
    static func local(_ time: Double, in clip: RenderTimeline.Cutaway) throws(PipelineError) -> Double {
        guard time.isFinite, time >= clip.outputStart - 0.04, time <= clip.outputEnd + 0.04 else {
            throw .user(String(format: "Time %.2f is outside the overlay (%.2f–%.2f)", time, clip.outputStart, clip.outputEnd))
        }
        return min(max(time, clip.outputStart), clip.outputEnd) - clip.outputStart + clip.mediaOffset
    }

    static func output(_ local: Double, in clip: RenderTimeline.Cutaway) -> Double {
        local - clip.mediaOffset + clip.outputStart
    }
}
