import EditDayCore
import Foundation

/// One thing on the timeline, with the keys `eday set` takes for it.
public struct TimelineItem: Codable, Sendable, Equatable {
    public struct Mark: Codable, Sendable, Equatable {
        public var id: String
        public var shape: String
        public var width: Double
        public var color: String
        /// Timeline seconds; `until` nil = to the end of the clip.
        public var start: Double
        public var until: Double?
        /// What it marks, how much bigger than pointed out, and whether it moves with its subject.
        public var name: String?
        public var grow: Double?
        public var follows: Bool?

        var line: String {
            let look = shape == "spotlight" ? "" : " width=\(TimelineItem.number(width)) color=\(color)"
            let extra = (name.map { " \"\(TimelineItem.short($0))\"" } ?? "", (grow.map { " grow=\(TimelineItem.number($0))" } ?? "") + (follows == true ? " (follows it)" : ""))
            return "mark \(id):\(extra.0) \(shape)\(look)\(extra.1) start=\(Format.number(start, 2)) until=\(until.map { Format.number($0, 2) } ?? "clip end")"
        }
    }

    public var kind: String
    /// Overlays and V1 clips are numbered separately and can both have a c1, so a V1 clip is `V1:c1`.
    public var id: String
    public var name: String
    public var lane: String
    /// Timeline seconds; nil when it has no place on the timeline. Hidden items have one.
    public var start: Double?
    public var end: Double?
    /// Editable values, by their `eday set` key.
    public var settings: [String: JSONValue]
    public var marks: [Mark]

    var line: String {
        let time = if let start, let end { "\(Format.number(start, 2))–\(Format.number(end, 2)) s" } else if kind == "audio" { "follows its V1 clip" } else { "not shown" }
        return "\"\(Self.short(name))\" id=\(id) \(kind) \(lane) \(time)"
    }

    var settingsLine: String? {
        guard !settings.isEmpty else { return nil }
        return "settings: " + settings.sorted { $0.key < $1.key }.map { "\($0.key)=\(Self.text($0.value))" }.joined(separator: " ")
    }

    func contains(_ time: Double) -> Bool { start.map { $0 <= time } ?? false && end.map { time < $0 } ?? false }

    static func short(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > 60 ? line.prefix(57) + "..." : line
    }

    static func number(_ value: Double) -> String { String(format: "%g", value) }

    private static func text(_ value: JSONValue) -> String {
        if let text = value.stringValue { return "\"\(short(text))\"" }
        if case .bool(let flag) = value { return flag ? "on" : "off" }
        if let number = value.doubleValue { return Self.number(number) }
        let data = (try? JSONEncoder().encode(value)) ?? Data()
        return short(String(decoding: data, as: UTF8.self))
    }
}

/// Everything on the timeline, top lane first: graphics, video tracks, V1 clips, audio. `eday timeline`.
public struct TimelineReport: Codable, Sendable, Equatable {
    public var title: String
    public var version: Int
    public var duration: Double
    public var items: [TimelineItem]
    /// How much every voice is enhanced, in words; `eday audio enhance` changes it.
    public var voice: String?

    public var humanLines: [String] {
        var lines = ["\(title) v\(version), \(Format.number(duration, 2)) s"]
        if let voice { lines.append("voice enhanced \(voice)") }
        for item in items {
            lines.append(item.line)
            if let settings = item.settingsLine { lines.append("  " + settings) }
            if !item.marks.isEmpty { lines.append("  marks: " + item.marks.map(\.id).joined(separator: ", ")) }
        }
        return lines
    }

    public static func load(projectDir: URL) async throws(PipelineError) -> TimelineReport {
        let opened = try await AgentEdits(projectDir: projectDir).open()
        return make(content: opened.content, version: opened.base.version, projectDir: projectDir)
    }

    static func make(content: SessionContent, version: Int, projectDir: URL) -> TimelineReport {
        let project = content.inputs.project
        let rows = EditorTrackState.load(directory: projectDir)
        let placed = Dictionary(content.editing.cutaways.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var items = project.cutaways.sorted { $0.lane > $1.lane }.map { c in
            overlay(c, clip: placed[c.id], hidden: hidden(c.hidden, row: rows.hidden.contains(c.lane)), content: content, projectDir: projectDir)
        }
        let cuts = Dictionary(project.cuts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let joins = Dictionary(content.timeline.joins.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        items += content.map.entries.map { e in
            let file = project.sources.first { $0.id == e.sourceId }.map { URL(fileURLWithPath: $0.path).lastPathComponent }
            return TimelineItem(kind: "clip", id: "V1:" + e.cutID, name: file ?? e.sourceId, lane: "V1", start: e.outputStart, end: e.outputEnd,
                                settings: stabilization("V1:" + e.cutID, content)
                                    .merging(hidden(cuts[e.cutID]?.hidden, row: rows.pictureHidden)) { a, _ in a }
                                    .merging(transition(joins[e.cutID])) { a, _ in a }
                                    .merging(framing(cuts[e.cutID])) { a, _ in a }
                                    .merging(picture(cuts[e.cutID], content)) { a, _ in a }, marks: marks("V1:" + e.cutID, content))
        }
        items += (project.audioMix?.tracks ?? []).map { track in
            TimelineItem(kind: "audio", id: track.id.uuidString, name: track.name, lane: "audio",
                         start: track.outputEnd.map { _ in max(0, track.offset + (track.trimIn ?? 0)) }, end: track.outputEnd,
                         settings: sound(track, content), marks: [])
        }
        return TimelineReport(title: project.title, version: version, duration: content.duration, items: items,
                              voice: project.audioMix?.enhancement.map(VoiceEnhance.text))
    }

    private static func marks(_ id: String, _ content: SessionContent) -> [TimelineItem.Mark] {
        guard let clip = try? MarkClip.find(id, in: content) else { return [] }
        return clip.marks(in: content.inputs.project).map {
            TimelineItem.Mark(id: $0.id, shape: $0.shape.rawValue, width: $0.width, color: $0.color, start: clip.output($0.start),
                              until: $0.end.map(clip.output), name: $0.name, grow: $0.grow, follows: $0.path == nil ? nil : true)
        }
    }

    /// Said in words when the whole track is off: `eday set` does not change that.
    private static func hidden(_ own: Bool?, row: Bool) -> [String: JSONValue] {
        row ? ["hidden": .string("with its track")] : own == true ? ["hidden": .bool(true)] : [:]
    }

    /// As words: `eday transition` changes it, not `eday set`.
    private static func transition(_ join: ClipJoin?) -> [String: JSONValue] {
        guard let join, let transition = join.transition else { return [:] }
        return ["transition": .string(transition.summary + (join.note.map { ", \($0)" } ?? ""))]
    }

    /// As words: `eday reframe` and `eday punch` change it, not `eday set`.
    private static func framing(_ cut: Cut?) -> [String: JSONValue] {
        var out: [String: JSONValue] = cut?.crop?.followsFace == true ? ["framing": .string("face")] : [:]
        // The zoom keys are the clip's zoom then.
        if let punch = cut?.punchIn, cut?.zoomKeyframes?.isEmpty != false { out["punchIn"] = .string("\(TimelineItem.number(punch.scale))") }
        return out
    }

    private static func placed(_ transform: OverlayTransform?, _ fades: ClipFades?) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        if let t = transform {
            out = ["x": .number(t.x), "y": .number(t.y), "scale": .number(t.scale), "opacity": .number(t.opacity)]
            if t.rotation != 0 { out["rotation"] = .number(t.rotation) }
        }
        if let fades { out["fadeIn"] = .number(fades.fadeIn); out["fadeOut"] = .number(fades.fadeOut) }
        return out
    }

    private static func picture(_ cut: Cut?, _ content: SessionContent) -> [String: JSONValue] {
        guard let cut else { return [:] }
        var out = placed(cut.transform, cut.fades)
        // `eday freeze` changes it, not `eday set`.
        if let moment = cut.freeze { out["freeze"] = .string("stands still, second \(Format.number(moment, 2)) of the recording") }
        let seen = cut.orientation
        if seen.rotation != 0 { out["rotation"] = .number(seen.rotation) }
        if seen.flipX { out["flipX"] = .bool(true) }
        if seen.flipY { out["flipY"] = .bool(true) }
        if cut.crop?.fits == true { out["fit"] = .bool(true) }
        if let blur = cut.backdrop?.blur { out["blur"] = .number(blur) }
        if let entry = content.map.entries.first(where: { $0.cutID == cut.id }), let ramp = entry.pace.ramp { out["ramp"] = .string(AgentEdits.rampText(ramp, entry)) }
        // `eday keyframes` changes it, not `eday set`.
        if let keys = cut.zoomKeyframes, !keys.isEmpty, let entry = content.map.entries.first(where: { $0.cutID == cut.id }) {
            out["zoom"] = .string(AgentEdits.zoomText(keys, entry))
        }
        if let note = content.timeline.fadeNote(cut.id) { out["fades"] = .string(note) }
        return out
    }

    /// As words: `eday audio` changes them, not `eday set`. A voice is named only where something could go down under it.
    private static func sound(_ track: ProjectAudioTrack, _ content: SessionContent) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        if let effect = track.effect { out["effect"] = .string("\(effect.kind), lands at \(Format.number(track.offset + effect.lands, 2)) s") }
        if let duck = track.duck {
            let why = track.isVoice ? "not used: this is a voice" : content.duckNote.map { $0.replacing("ducking: ", with: "") }
            out["duck"] = .string("\(TimelineItem.number(duck.by)) dB under speech" + (why.map { ", \($0)" } ?? ""))
        }
        if let volume = content.volumeText(track) { out["volume"] = .string(volume) }
        if track.isVoiceOver, content.timeline.speech != nil { out["voice"] = .bool(true) }
        return out
    }

    /// As words: `eday stabilize` changes it, not `eday set`.
    private static func stabilization(_ id: String, _ content: SessionContent) -> [String: JSONValue] {
        guard let clip = try? MarkClip.find(id, in: content), let s = clip.stabilization(in: content.inputs.project) else { return [:] }
        return ["stabilize": .string("\(TimelineItem.number(s.strength))" + (s.hold == nil ? "" : ", held still"))]
    }

    private static func overlay(_ c: Cutaway, clip: RenderTimeline.Cutaway?, hidden: [String: JSONValue], content: SessionContent, projectDir: URL) -> TimelineItem {
        var settings = stabilization(c.id, content).merging(hidden) { a, _ in a }.merging(placed(c.transform, c.fades)) { a, _ in a }
        for end in OverlayEnd.allCases {
            guard let animation = c[animation: end] else { continue }
            settings[end == .in ? "animateIn" : "animateOut"] = .string(animation.summary(end) + (animation.kind.isKnown ? "" : " (not drawn: made by a newer EditDay)"))
        }
        if c.includeAudio == true { settings["sound"] = .bool(true) }
        if c.placement != .full {
            settings["placement"] = .string(c.placement.rawValue + (c.placement.isRendered ? "" : " (not drawn: made by a newer EditDay)"))
        }
        if c.placement.side != nil {
            settings["share"] = .number(c.split?.share ?? 0.5)
            if let gap = c.split?.gap, gap != 0 { settings["gap"] = .number(gap) }
        }
        if c.kind == .motion {
            var values = c.params?["values"] ?? .object([:])
            if let schema = try? MotionSettings.schema(params: c.params, projectDir: projectDir) {
                values = MotionSettings.filled(values, schema: schema)
            }
            for (name, value) in values.objectValue ?? [:] { settings["values." + name] = value }
            if TextCard.isCard(c) {
                let box = TextCard.box(c, inputs: content.inputs)
                settings["values.width"] = .number((box.width * 1000).rounded() / 10)
                settings["values.align"] = .string(box.align)
                settings["values.outlineWidth"] = .number(TextCard.outlineWidth(c.params?["values"]))
                for end in OverlayEnd.allCases where TextCard.hasSoftEnd(c, end) {
                    settings[end == .in ? "animateIn" : "animateOut"] = .string("soft (this older card's own fade; none removes it)")
                }
            }
        }
        return TimelineItem(kind: c.kind.rawValue, id: c.id, name: c.title, lane: Cutaway.laneName(c.lane),
                            start: clip?.outputStart, end: clip?.outputEnd, settings: settings, marks: marks(c.id, content))
    }
}
