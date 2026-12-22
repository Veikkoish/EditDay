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
                let view = CameraView(x: f["x"]?.doubleValue ?? 0.5, y: f["y"]?.doubleValue ?? 0.5,
                                      zoom: f["zoom"]?.doubleValue ?? 1, rotation: f["rotation"]?.doubleValue ?? 0)
                guard view.isValid else { throw .user("Invalid camera stop: x/y 0–1, zoom 0.2–20, rotation ±180") }
                let hold = f["hold"]?.doubleValue ?? 0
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
            let clip = try AgentTime.overlay(id, o.content)
            var out = adding ? o.project.cutaways.first { $0.id == id }?.highlights ?? [] : []
            var made: [String] = []
            for item in list {
                let f = try Self.fields(item, ["shape", "x", "y", "w", "h", "time", "until", "draw", "color", "width"])
                guard let x = f["x"]?.doubleValue, let y = f["y"]?.doubleValue, let w = f["w"]?.doubleValue, let h = f["h"]?.doubleValue,
                      let shape = PictureHighlight.Shape(rawValue: f["shape"]?.stringValue ?? "ellipse") else {
                    throw .user("Each mark needs x, y, w, h and a shape: ellipse, box, underline or spotlight")
                }
                var n = 1
                while out.contains(where: { $0.id == "h\(n)" }) { n += 1 }
                let until: Double? = f["until"] == nil ? nil : try Self.time(f["until"], in: clip)
                let mark = PictureHighlight(id: "h\(n)", shape: shape, rect: .init(x: x, y: y, width: w, height: h),
                    start: try Self.time(f["time"], in: clip), end: until, draw: f["draw"]?.doubleValue ?? 0.5,
                    color: f["color"]?.stringValue ?? PictureHighlight.defaultColor, width: f["width"]?.doubleValue ?? 0.01)
                guard mark.isValid else { throw .user("Invalid mark \(made.count + 1)") }
                out.append(mark)
                made.append(mark.id)
            }
            let saved = try await o.session.setHighlights(id: id, highlights: out, expected: o.base)
            return (saved, id, made.isEmpty ? "cleared the marks on \(id)" : "marks on \(id): \(made.joined(separator: ", "))")
        }
    }

    public func removeHighlight(_ id: String, mark: String) async throws(PipelineError) -> AgentEditResult {
        try await perform { o throws(PipelineError) in
            let marks = o.project.cutaways.first { $0.id == id }?.highlights ?? []
            guard marks.contains(where: { $0.id == mark }) else { throw .user("no mark '\(mark)' on \(id)") }
            let saved = try await o.session.setHighlights(id: id, highlights: marks.filter { $0.id != mark }, expected: o.base)
            return (saved, id, "removed mark \(mark) from \(id)")
        }
    }

    /// `keys`: `[{time, x, y, scale, opacity, interpolation}]`; an empty list removes the animation.
    public func keyframes(_ id: String, keys: JSONValue) async throws(PipelineError) -> AgentEditResult {
        guard let list = keys.arrayValue else { throw .user("keys must be a JSON list") }
        return try await perform { o throws(PipelineError) in
            let clip = try AgentTime.overlay(id, o.content)
            var out: [OverlayKeyframe] = []
            for item in list {
                let f = try Self.fields(item, ["time", "x", "y", "scale", "opacity", "interpolation"])
                let transform = OverlayTransform(x: f["x"]?.doubleValue ?? 0, y: f["y"]?.doubleValue ?? 0,
                                                 scale: f["scale"]?.doubleValue ?? 1, opacity: f["opacity"]?.doubleValue ?? 1)
                guard transform.isValid else { throw .user("Invalid key: x/y -2…2, scale 0.1…4, opacity 0…1") }
                guard let interpolation = KeyframeInterpolation(rawValue: f["interpolation"]?.stringValue ?? "smooth") else {
                    throw .user("interpolation is smooth, linear or hold")
                }
                out.append(OverlayKeyframe(time: try Self.time(f["time"], in: clip), transform: transform, interpolation: interpolation))
            }
            let saved = try await o.session.setOverlayKeyframes(id: id, keys: out, expected: o.base)
            return (saved, id, out.isEmpty ? "cleared the keyframes on \(id)" : "\(counted(out.count, "keyframe")) on \(id)")
        }
    }

    /// Writes the edited frame at `time` to `derived/agent-frame.png` and returns its path.
    public func frame(at time: Double) async throws(PipelineError) -> URL {
        guard time.isFinite, time >= 0 else { throw .user("Invalid time") }
        let content = try await open().content
        let image = try await StillFrame.image(content: content, atOutput: time)
        let url = projectDir.appendingPathComponent("derived/agent-frame.png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw .user("Cannot create a still frame.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw .user("Cannot write the still frame.") }
        return url
    }

    private static func fields(_ item: JSONValue, _ known: Set<String>) throws(PipelineError) -> [String: JSONValue] {
        guard let fields = item.objectValue else { throw .user("Expected a list of objects") }
        if let odd = fields.keys.sorted().first(where: { !known.contains($0) }) { throw .user("Unknown field: " + odd) }
        return fields
    }

    private static func time(_ value: JSONValue?, in clip: RenderTimeline.Cutaway) throws(PipelineError) -> Double {
        guard let time = value?.doubleValue else { throw .user("Missing time (timeline seconds)") }
        return try AgentTime.local(time, in: clip)
    }
}
