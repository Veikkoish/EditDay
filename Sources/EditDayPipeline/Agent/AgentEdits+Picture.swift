import EditDayCore
import Foundation
import ImageIO

/// Camera moves, marks, transform keys and stills. Times are timeline seconds, the same as in `eday timeline`.
extension AgentEdits {
    public func camera(_ id: String, preset name: String) async throws(PipelineError) -> AgentEditResult {
        guard let preset = CameraPreset(rawValue: name) else {
            throw .user("Unknown preset. Use: " + CameraPreset.allCases.map(\.rawValue).joined(separator: ", "))
        }
        return try await perform { o throws(PipelineError) in
            let clip = try AgentTime.overlay(id, o.content)
            let keys = preset.keys(over: clip.mediaOffset...(clip.mediaOffset + clip.duration))
            return (try await o.session.setCamera(id: id, keys: keys, expected: o.base), id, "camera \(name) on \(id)")
        }
    }

    /// `stops`: `[{time, hold, x, y, zoom, rotation}]`; an empty list removes the camera move.
    public func camera(_ id: String, stops: JSONValue) async throws(PipelineError) -> AgentEditResult {
        guard let list = stops.arrayValue else { throw .user("stops must be a JSON list") }
        return try await perform { o throws(PipelineError) in
            let clip = try AgentTime.overlay(id, o.content)
            var out: [CameraStop] = []
            for item in list {
                let f = try Self.fields(item, ["time", "hold", "x", "y", "zoom", "rotation"])
                let view = CameraView(x: try Self.number(f, "x") ?? 0.5, y: try Self.number(f, "y") ?? 0.5,
                                      zoom: try Self.number(f, "zoom") ?? 1, rotation: try Self.number(f, "rotation") ?? 0)
                guard view.isValid else { throw .user("Invalid camera stop: x/y 0–1, zoom 0.2–20, rotation ±180") }
                let hold = try Self.number(f, "hold") ?? 0
                guard hold >= 0 else { throw .user("Invalid hold") }
                out.append(CameraStop(time: try Self.time(f["time"], in: clip), hold: hold, view: view))
            }
            let saved = try await o.session.setCamera(id: id, keys: CameraPath.keys(stops: out), expected: o.base)
            return (saved, id, out.isEmpty ? "cleared the camera on \(id)" : "camera on \(id): \(counted(out.count, "stop"))")
        }
    }

    /// `marks`: `[{shape, x, y, w, h, time, until, draw, color, width}]`. Replaces the clip's marks, or adds to them.
    public func highlights(_ id: String, marks: JSONValue, adding: Bool) async throws(PipelineError) -> AgentEditResult {
        guard let list = marks.arrayValue else { throw .user("marks must be a JSON list") }
        return try await perform { o throws(PipelineError) in
            let clip = try MarkClip.find(id, in: o.content)
            var out = adding ? clip.marks(in: o.project) : []
            var made: [String] = []
            for item in list {
                let f = try Self.fields(item, ["shape", "x", "y", "w", "h", "time", "until", "draw", "color", "width"])
                guard let x = f["x"]?.doubleValue, let y = f["y"]?.doubleValue, let w = f["w"]?.doubleValue, let h = f["h"]?.doubleValue,
                      let shape = PictureHighlight.Shape(rawValue: try Self.string(f, "shape") ?? "ellipse") else {
                    throw .user("Each mark needs x, y, w, h and a shape: ellipse, box, underline or spotlight")
                }
                let until: Double? = f["until"] == nil ? nil : try clip.local(Self.time(f["until"]))
                let mark = PictureHighlight(id: MarkClip.freshID(out), shape: shape, rect: .init(x: x, y: y, width: w, height: h),
                    start: try clip.local(Self.time(f["time"])), end: until, draw: try Self.number(f, "draw") ?? 0.5,
                    color: try Self.string(f, "color") ?? PictureHighlight.defaultColor, width: try Self.number(f, "width") ?? 0.01)
                guard mark.isValid else {
                    throw .user("Invalid mark \(made.count + 1): x, y, w and h are parts of the picture (0–1), w and h above 0, "
                        + "until comes after time, draw is 0–30 s, color #RRGGBB, width 0.001–0.1")
                }
                out.append(mark)
                made.append(mark.id)
            }
            let saved = try await o.session.setHighlights(id: id, highlights: out, expected: o.base)
            return (saved, id, out.isEmpty ? "cleared the marks on \(id)" : made.isEmpty ? "no marks added to \(id)" : "marks on \(id): \(made.joined(separator: ", "))")
        }
    }

    public func removeHighlight(_ id: String, mark: String) async throws(PipelineError) -> AgentEditResult {
        try await perform { o throws(PipelineError) in
            let marks = try MarkClip.find(id, in: o.content).marks(in: o.project)
            _ = try Self.mark(mark, in: marks, clip: id)
            let saved = try await o.session.setHighlights(id: id, highlights: marks.filter { $0.id != mark }, expected: o.base)
            return (saved, id, "removed mark \(mark) from \(id)")
        }
    }

    /// `keys`: `[{time, x, y, scale, opacity, rotation, interpolation}]`; an empty list removes the animation. A V1 clip takes only a zoom.
    public func keyframes(_ id: String, keys: JSONValue) async throws(PipelineError) -> AgentEditResult {
        guard let list = keys.arrayValue else { throw .user("keys must be a JSON list") }
        if id.hasPrefix("V1:") { return try await zoom(id, keys: list) }
        return try await perform { o throws(PipelineError) in
            let clip = try AgentTime.overlay(id, o.content)
            var out: [OverlayKeyframe] = []
            for item in list {
                let f = try Self.fields(item, ["time", "x", "y", "scale", "opacity", "rotation", "interpolation"])
                let transform = OverlayTransform(x: try Self.number(f, "x") ?? 0, y: try Self.number(f, "y") ?? 0,
                                                 scale: try Self.number(f, "scale") ?? 1, opacity: try Self.number(f, "opacity") ?? 1,
                                                 rotation: try Self.number(f, "rotation") ?? 0)
                guard transform.isValid else { throw .user("Invalid key: x/y -2…2, scale 0.1…4, opacity 0…1, rotation -360…360") }
                out.append(OverlayKeyframe(time: try Self.time(f["time"], in: clip), transform: transform, interpolation: try Self.interpolation(f)))
            }
            let saved = try await o.session.setOverlayKeyframes(id: id, keys: out, expected: o.base)
            return (saved, id, out.isEmpty ? "cleared the keyframes on \(id)" : "\(counted(out.count, "keyframe")) on \(id)")
        }
    }

    /// Writes the edited frame at `time` to `derived/agent-frame.png` and returns its path.
    public func frame(at time: Double) async throws(PipelineError) -> URL {
        guard time.isFinite, time >= 0 else { throw .user("Invalid time") }
        let content = try await open().content
        guard time <= content.duration + 1e-6 else { throw .user("The video ends at \(Format.number(content.duration, 2)) s") }
        let image = try await StillFrame.image(content: content, atOutput: time)
        let url = projectDir.appendingPathComponent("derived/agent-frame.png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw .user("Cannot create a still frame.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw .user("Cannot write the still frame.") }
        return url
    }

    static func fields(_ item: JSONValue, _ known: Set<String>) throws(PipelineError) -> [String: JSONValue] {
        guard let fields = item.objectValue else { throw .user("Expected a list of objects") }
        if let odd = fields.keys.sorted().first(where: { !known.contains($0) }) { throw .user("Unknown field: " + odd) }
        return fields
    }

    /// Nil when it was not given. A number in quotes is refused: it would silently count as the default.
    static func number(_ fields: [String: JSONValue], _ key: String) throws(PipelineError) -> Double? {
        guard let value = fields[key], value != .null else { return nil }
        guard let number = value.doubleValue else { throw .user("\(key) must be a number") }
        return number
    }

    static func interpolation(_ fields: [String: JSONValue]) throws(PipelineError) -> KeyframeInterpolation {
        guard let value = KeyframeInterpolation(rawValue: try string(fields, "interpolation") ?? "smooth") else {
            throw .user("interpolation is smooth, linear or hold")
        }
        return value
    }

    private static func string(_ fields: [String: JSONValue], _ key: String) throws(PipelineError) -> String? {
        guard let value = fields[key], value != .null else { return nil }
        guard let string = value.stringValue else { throw .user("\(key) must be a string") }
        return string
    }

    private static func time(_ value: JSONValue?, in clip: RenderTimeline.Cutaway) throws(PipelineError) -> Double {
        try AgentTime.local(time(value), in: clip)
    }

    static func time(_ value: JSONValue?) throws(PipelineError) -> Double {
        guard let time = value?.doubleValue else { throw .user("Missing time (timeline seconds)") }
        return time
    }
}
