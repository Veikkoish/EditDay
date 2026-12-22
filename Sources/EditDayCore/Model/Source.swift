import Foundation

/// A media source referenced by cuts. Unknown JSON fields are kept in `extras`.
public struct Source: Codable, Sendable, Equatable {
    public var id: String
    /// `sha256:<hex>` content hash.
    public var mediaId: String
    /// Project-relative path, e.g. `media/raw.mp4`.
    public var path: String
    public var role: SourceRole
    /// ffprobe display-matrix degrees (e.g. -90).
    public var rotation: Int
    /// Seconds.
    public var duration: Double
    /// Size after rotation.
    public var display: PixelSize?
    public var fps: Double?
    public var hasAudio: Bool?
    /// How the file was rendered from a Blender model; nil for every other source.
    public var blender: BlenderRecipe?
    public var extras: [String: JSONValue]

    public init(
        id: String, mediaId: String, path: String, role: SourceRole = .talent, rotation: Int = 0,
        duration: Double, display: PixelSize? = nil, fps: Double? = nil, hasAudio: Bool? = nil,
        blender: BlenderRecipe? = nil, extras: [String: JSONValue] = [:]
    ) {
        self.id = id; self.mediaId = mediaId; self.path = path; self.role = role
        self.rotation = rotation; self.duration = duration; self.display = display
        self.fps = fps; self.hasAudio = hasAudio; self.blender = blender; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys {
        case id, mediaId, path, role, rotation, duration, display, fps, hasAudio, blender
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        mediaId = try c.decode(String.self, forKey: .mediaId)
        path = try c.decode(String.self, forKey: .path)
        role = try c.decode(SourceRole.self, forKey: .role)
        rotation = try c.decode(Int.self, forKey: .rotation)
        duration = try c.decode(Double.self, forKey: .duration)
        display = try c.decodeIfPresent(PixelSize.self, forKey: .display)
        fps = try c.decodeIfPresent(Double.self, forKey: .fps)
        hasAudio = try c.decodeIfPresent(Bool.self, forKey: .hasAudio)
        blender = try c.decodeIfPresent(BlenderRecipe.self, forKey: .blender)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(mediaId, forKey: .mediaId)
        try c.encode(path, forKey: .path)
        try c.encode(role, forKey: .role)
        try c.encode(rotation, forKey: .rotation)
        try c.encode(duration, forKey: .duration)
        try c.encodeIfPresent(display, forKey: .display)
        try c.encodeIfPresent(fps, forKey: .fps)
        try c.encodeIfPresent(hasAudio, forKey: .hasAudio)
        try c.encodeIfPresent(blender, forKey: .blender)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
