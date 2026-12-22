import Foundation

/// How a source was rendered from a Blender model: enough to render it again, larger or with a change.
/// Data only. Unknown JSON fields are kept in `extras`.
public struct BlenderRecipe: Codable, Sendable, Equatable {
    /// The model. Project-relative for files in the project's `blender/` folder, else absolute.
    public var blend: String
    /// A saved copy of the open file's unsaved state, rendered instead of `blend` while `blend` is older.
    public var copy: String?
    /// Scene name; nil = the file's active scene.
    public var scene: String?
    /// Objects or collections the camera frames; empty = everything but floors.
    public var subject: [String]
    /// `orbit`, `push`, `slide`, `explode`, `buildup`, `file` or `custom`.
    public var shot: String
    /// Shot and picture settings (turn, zoom, materials…); see `BlenderShotSettings` in Pipeline.
    public var values: [String: JSONValue]
    /// Animation script of a `custom` shot, project-relative.
    public var script: String?
    /// Length of the whole shot, seconds.
    public var duration: Double
    /// `studio` (the house look) or `file`.
    public var look: String
    /// `dark`, `transparent` or `file`.
    public var background: String

    /// `draft`, `medium` or `final`.
    public var quality: String
    public var samples: Int
    /// Every n-th frame was rendered and held.
    public var step: Int
    /// The part of the shot the file holds, in shot seconds: `file time = shot time - start`.
    public var start: Double
    public var end: Double
    /// Digest of everything that decides the picture; also in the file name.
    public var hash: String
    public var extras: [String: JSONValue]

    public init(blend: String, copy: String? = nil, scene: String? = nil, subject: [String] = [], shot: String = "orbit",
                values: [String: JSONValue] = [:], script: String? = nil, duration: Double, look: String = "studio",
                background: String = "dark", quality: String = "draft", samples: Int = 8, step: Int = 3,
                start: Double = 0, end: Double? = nil, hash: String = "", extras: [String: JSONValue] = [:]) {
        self.blend = blend; self.copy = copy; self.scene = scene; self.subject = subject; self.shot = shot
        self.values = values; self.script = script; self.duration = duration; self.look = look
        self.background = background; self.quality = quality; self.samples = samples; self.step = step
        self.start = start; self.end = end ?? duration; self.hash = hash; self.extras = extras
    }

    /// The same shot: equal apart from how well and which part of it was rendered.
    public func isSameShot(as other: Self) -> Bool {
        func shot(_ r: Self) -> Self {
            var r = r
            r.quality = ""; r.samples = 0; r.step = 1; r.start = 0; r.end = 0; r.hash = ""
            return r
        }
        return shot(self) == shot(other)
    }

    /// Frames of the shot that the file holds.
    public func frames(fps: Double) -> Range<Int> {
        let first = Int((start * fps).rounded())
        return first..<max(first + 1, Int((end * fps).rounded()))
    }

    enum CodingKeys: String, ExtrasCodingKeys {
        case blend, copy, scene, subject, shot, values, script, duration, look, background
        case quality, samples, step, start, end, hash
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blend = try c.decode(String.self, forKey: .blend)
        copy = try c.decodeIfPresent(String.self, forKey: .copy)
        scene = try c.decodeIfPresent(String.self, forKey: .scene)
        subject = try c.decodeIfPresent([String].self, forKey: .subject) ?? []
        shot = try c.decodeIfPresent(String.self, forKey: .shot) ?? "orbit"
        values = try c.decodeIfPresent([String: JSONValue].self, forKey: .values) ?? [:]
        script = try c.decodeIfPresent(String.self, forKey: .script)
        duration = try c.decode(Double.self, forKey: .duration)
        look = try c.decodeIfPresent(String.self, forKey: .look) ?? "studio"
        background = try c.decodeIfPresent(String.self, forKey: .background) ?? "dark"
        quality = try c.decodeIfPresent(String.self, forKey: .quality) ?? "draft"
        samples = try c.decodeIfPresent(Int.self, forKey: .samples) ?? 8
        step = max(1, try c.decodeIfPresent(Int.self, forKey: .step) ?? 1)
        start = try c.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try c.decodeIfPresent(Double.self, forKey: .end) ?? duration
        hash = try c.decodeIfPresent(String.self, forKey: .hash) ?? ""
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(blend, forKey: .blend)
        try c.encodeIfPresent(copy, forKey: .copy)
        try c.encodeIfPresent(scene, forKey: .scene)
        if !subject.isEmpty { try c.encode(subject, forKey: .subject) }
        try c.encode(shot, forKey: .shot)
        if !values.isEmpty { try c.encode(values, forKey: .values) }
        try c.encodeIfPresent(script, forKey: .script)
        try c.encode(duration, forKey: .duration)
        try c.encode(look, forKey: .look)
        try c.encode(background, forKey: .background)
        try c.encode(quality, forKey: .quality)
        try c.encode(samples, forKey: .samples)
        try c.encode(step, forKey: .step)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encode(hash, forKey: .hash)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
