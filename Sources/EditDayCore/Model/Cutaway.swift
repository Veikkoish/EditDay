import Foundation

/// An overlay between two anchors (photo, motion graphic, …). Unknown JSON fields are kept in `extras`.
public struct Cutaway: Codable, Sendable, Equatable {
    public var id: String
    /// What it is called on the timeline, e.g. "Coil circles". Nil = named after its text, template or file.
    public var name: String?
    public var start: Anchor
    public var end: Anchor
    public var placement: CutawayPlacement
    /// How the picture is shared when `placement` is a side (nil = half and half).
    public var split: SplitSettings?
    public var kind: CutawayKind
    /// Project-relative asset path.
    public var asset: String?
    /// Motion preset name, e.g. `slow-push`.
    public var motion: String?
    /// Kind-specific parameters (e.g. motion template values).
    public var params: JSONValue?
    /// Stacking lane: `0`/`1` are the graphics lanes G1/G2; negative lanes are the extra video tracks
    /// (`-1` = V2, `-2` = V3, …) that sit between V1 (the talking head) and the graphics.
    public var lane: Int = 0
    public static let maxVideoTracks = 8
    /// Opt in to source sound; old projects and graphics remain silent.
    public var includeAudio: Bool?
    public var mediaOffset: Double = 0
    public var manualRange: ClosedRange<Double>?
    public var motionRange: ClosedRange<Double>?
    public var transform: OverlayTransform?
    public var transformKeyframes: [OverlayKeyframe]?
    /// Camera moves over a photo or video, inside its frame.
    public var camera: [CameraKeyframe]?
    /// Marks drawn on a photo or video.
    public var highlights: [PictureHighlight]?
    /// Steadies a shaky video (nil = as recorded).
    public var stabilize: Stabilization?
    public var fades: ClipFades?
    /// How it comes in and goes out, besides fading (nil = it is just there).
    public var animateIn: OverlayAnimation?
    public var animateOut: OverlayAnimation?
    /// Colour grade of a photo or video (nil = untouched).
    public var adjust: ColorAdjust?
    /// Whether the grade of the whole video is drawn on it (nil = on a video yes, on a photo no; never on motion graphics).
    public var videoGrade: Bool?
    /// True = left out of the video but kept on the timeline (nil = shown).
    public var hidden: Bool?
    public var extras: [String: JSONValue]

    public init(
        id: String, start: Anchor, end: Anchor, placement: CutawayPlacement = .full,
        kind: CutawayKind, asset: String? = nil, motion: String? = nil, params: JSONValue? = nil,
        extras: [String: JSONValue] = [:]
    ) {
        self.id = id; self.start = start; self.end = end; self.placement = placement
        self.kind = kind; self.asset = asset; self.motion = motion; self.params = params
        self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys {
        case id, name, start, end, placement, kind, asset, motion, params, lane, mediaOffset, manualRange, motionRange, includeAudio, transform, transformKeyframes, fades, animateIn, animateOut, camera, highlights, adjust, videoGrade, stabilize, hidden, split
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        start = try c.decode(Anchor.self, forKey: .start)
        end = try c.decode(Anchor.self, forKey: .end)
        placement = try c.decode(CutawayPlacement.self, forKey: .placement)
        split = try c.decodeIfPresent(SplitSettings.self, forKey: .split)
        kind = try c.decode(CutawayKind.self, forKey: .kind)
        asset = try c.decodeIfPresent(String.self, forKey: .asset)
        motion = try c.decodeIfPresent(String.self, forKey: .motion)
        params = try c.decodeJSONIfPresent(forKey: .params)
        lane = try c.decodeIfPresent(Int.self, forKey: .lane) ?? 0
        includeAudio = try c.decodeIfPresent(Bool.self, forKey: .includeAudio)
        mediaOffset = try c.decodeIfPresent(Double.self, forKey: .mediaOffset) ?? 0
        manualRange = try c.decodeIfPresent(ClosedRange<Double>.self, forKey: .manualRange)
        motionRange = try c.decodeIfPresent(ClosedRange<Double>.self, forKey: .motionRange)
        fades = try c.decodeIfPresent(ClipFades.self, forKey: .fades)
        animateIn = try c.decodeIfPresent(OverlayAnimation.self, forKey: .animateIn)
        animateOut = try c.decodeIfPresent(OverlayAnimation.self, forKey: .animateOut)
        transform = try c.decodeIfPresent(OverlayTransform.self, forKey: .transform)
        transformKeyframes = try c.decodeIfPresent([OverlayKeyframe].self, forKey: .transformKeyframes)
        camera = try c.decodeIfPresent([CameraKeyframe].self, forKey: .camera)
        highlights = try c.decodeIfPresent([PictureHighlight].self, forKey: .highlights)
        adjust = try c.decodeIfPresent(ColorAdjust.self, forKey: .adjust)
        videoGrade = try c.decodeIfPresent(Bool.self, forKey: .videoGrade)
        stabilize = try c.decodeIfPresent(Stabilization.self, forKey: .stabilize)
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encode(placement, forKey: .placement)
        try c.encodeIfPresent(split, forKey: .split)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(asset, forKey: .asset)
        try c.encodeIfPresent(motion, forKey: .motion)
        try c.encodeIfPresent(params, forKey: .params)
        try c.encodeIfPresent(includeAudio, forKey: .includeAudio)
        if lane != 0 { try c.encode(lane, forKey: .lane) }
        if mediaOffset != 0 { try c.encode(mediaOffset, forKey: .mediaOffset) }
        try c.encodeIfPresent(manualRange, forKey: .manualRange)
        try c.encodeIfPresent(motionRange, forKey: .motionRange)
        try c.encodeIfPresent(transform, forKey: .transform)
        try c.encodeIfPresent(transformKeyframes, forKey: .transformKeyframes)
        try c.encodeIfPresent(fades, forKey: .fades)
        try c.encodeIfPresent(animateIn, forKey: .animateIn)
        try c.encodeIfPresent(animateOut, forKey: .animateOut)
        try c.encodeIfPresent(camera, forKey: .camera)
        try c.encodeIfPresent(highlights, forKey: .highlights)
        try c.encodeIfPresent(adjust, forKey: .adjust)
        try c.encodeIfPresent(videoGrade, forKey: .videoGrade)
        try c.encodeIfPresent(stabilize, forKey: .stabilize)
        try c.encodeIfPresent(hidden, forKey: .hidden)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}

extension Cutaway {
    public static let maxNameLength = 80

    /// The name to show for it: its own, else its card text, template, page or file.
    public var title: String {
        if let name, !name.isEmpty { return name }
        func file(_ path: String) -> String { URL(fileURLWithPath: path).lastPathComponent }
        guard kind == .motion else { return asset.map(file) ?? id }
        if let text = params?["values"]?["text"]?.stringValue, !text.isEmpty,
           params?["template"]?.stringValue == "text-card" { return text }
        if let template = params?["template"]?.stringValue { return template }
        return params?["html"]?.stringValue.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? id
    }

    /// `text` as a clip name: trimmed, one line, at most `maxNameLength` characters. Nil when nothing is left.
    public static func cleanName(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : String(line.prefix(maxNameLength))
    }

    /// "G1"/"G2" for graphics lanes, "V2", "V3"… for video tracks.
    public static func laneName(_ lane: Int) -> String { lane >= 0 ? "G\(lane + 1)" : "V\(1 - lane)" }

    /// The lane called `name` (`G1`, `V2`, or the raw number); nil when there is none.
    public static func lane(named name: String) -> Int? {
        let number = Int(name.dropFirst())
        let lane: Int? = switch name.first?.uppercased() {
        case "G": number.map { $0 - 1 }.flatMap { $0 >= 0 ? $0 : nil }
        case "V": number.map { 1 - $0 }.flatMap { $0 < 0 ? $0 : nil }
        default: Int(name)
        }
        return lane.flatMap { (-maxVideoTracks...1).contains($0) ? $0 : nil }
    }
}
