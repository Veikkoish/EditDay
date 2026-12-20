import Foundation

/// An overlay between two anchors (photo, motion graphic, …). Unknown JSON fields are kept in `extras`.
public struct Cutaway: Codable, Sendable, Equatable {
    public var id: String
    public var start: Anchor
    public var end: Anchor
    public var placement: CutawayPlacement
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
    public var fades: ClipFades?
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
        case id, start, end, placement, kind, asset, motion, params, lane, mediaOffset, manualRange, motionRange, includeAudio, transform, transformKeyframes, fades
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        start = try c.decode(Anchor.self, forKey: .start)
        end = try c.decode(Anchor.self, forKey: .end)
        placement = try c.decode(CutawayPlacement.self, forKey: .placement)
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
        transform = try c.decodeIfPresent(OverlayTransform.self, forKey: .transform)
        transformKeyframes = try c.decodeIfPresent([OverlayKeyframe].self, forKey: .transformKeyframes)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encode(placement, forKey: .placement)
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
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
