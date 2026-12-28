import Foundation

/// Framing for a cut. Unknown JSON fields are kept in `extras`.
public struct Crop: Codable, Sendable, Equatable {
    /// `center`, or `auto-face`, which alone shows the middle too: older projects may say it and must not change. Or `fit`: the
    /// whole picture, with room around it. One word for all, so a clip that shows everything cannot go with a face.
    public var mode: String
    /// With `auto-face`: keep the speaker's face in the frame. Where the faces are is measured, never stored here.
    public var follow: Bool?
    /// Mode-specific parameters.
    public var params: JSONValue?
    public var extras: [String: JSONValue]

    public init(mode: String, follow: Bool? = nil, params: JSONValue? = nil, extras: [String: JSONValue] = [:]) {
        self.mode = mode; self.follow = follow; self.params = params; self.extras = extras
    }

    public static let autoFace = "auto-face"
    public var followsFace: Bool { mode == Self.autoFace && follow == true }

    /// `crop` with following switched on or off; other fields stay. Nil when nothing is left to say.
    public static func following(_ on: Bool, _ crop: Crop?) -> Crop? {
        guard on != (crop?.followsFace ?? false) else { return crop }
        var out = crop ?? Crop(mode: autoFace)
        if on { (out.mode, out.follow) = (autoFace, true); return out }
        out.follow = nil
        return out == Crop(mode: autoFace) ? nil : out
    }

    public static let fit = "fit"
    /// The whole picture lies inside the frame, instead of filling it.
    public var fits: Bool { mode == Self.fit }

    /// `crop` with fitting switched on or off; other fields stay. Nil when nothing is left to say.
    public static func fitting(_ on: Bool, _ crop: Crop?) -> Crop? {
        guard on != (crop?.fits ?? false) else { return crop }
        var out = crop ?? Crop(mode: fit)
        (out.mode, out.follow) = (on ? fit : "center", nil)
        return out == Crop(mode: "center") ? nil : out
    }

    enum CodingKeys: String, ExtrasCodingKeys { case mode, follow, params }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decode(String.self, forKey: .mode)
        follow = try c.decodeIfPresent(Bool.self, forKey: .follow)
        params = try c.decodeJSONIfPresent(forKey: .params)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mode, forKey: .mode)
        try c.encodeIfPresent(follow, forKey: .follow)
        try c.encodeIfPresent(params, forKey: .params)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}

/// A kept range of a source. `in`/`out` are in source time (seconds).
/// Unknown JSON fields are kept in `extras`.
public struct Cut: Codable, Sendable, Equatable {
    public var id: String
    /// Source id.
    public var source: String
    public var `in`: Double
    public var out: Double
    /// Optional output position. Absent cuts follow the previous cut as in older projects.
    public var outputStart: Double?
    /// Nil follows the source audio. False mutes this picture's linked sound.
    public var includeAudio: Bool?
    public var crop: Crop?
    /// Playback speed multiplier (nil = 1). Output length is `pace.length(from: in, to: out)`.
    public var speed: Double?
    /// Speed that changes inside the clip, times `speed` (nil = it does not).
    public var ramp: SpeedRamp?
    /// The picture stands still on this second of the source (nil = it plays). `in…out` then only say how long, see `FreezeFrame`.
    public var freeze: Double?
    /// Basic picture adjustments (nil = untouched).
    public var adjust: ColorAdjust?
    /// Whether the grade of the whole video is drawn on it (nil = yes).
    public var videoGrade: Bool?
    /// Optional zoom animation in source time.
    public var zoomKeyframes: [ZoomKeyframe]?
    /// Marks on the picture. Their times are source time, so both halves of a split clip keep them.
    public var highlights: [PictureHighlight]?
    /// Steadies a shaky picture (nil = as recorded).
    public var stabilize: Stabilization?
    /// Shows it a little closer (nil = as recorded). Not drawn while there are zoom keys: those are the clip's zoom then.
    public var punchIn: PunchIn?
    /// True = its picture is not shown; the sound plays on (nil = shown).
    public var hidden: Bool?
    /// How the video goes into this clip from the one before (nil = a plain cut).
    public var transition: ClipTransition?
    /// Where the picture lies on the canvas, how big and how see-through (nil = it fills the canvas).
    public var transform: OverlayTransform?
    /// Fades of the picture from and to what is behind it, in timeline seconds. The sound does not fade.
    public var fades: ClipFades?
    /// Turned clockwise in degrees, filling the frame (nil = as recorded).
    public var rotation: Double?
    /// Mirrored left to right, and top to bottom, before it is turned (nil = as recorded).
    public var flipX: Bool?
    public var flipY: Bool?
    /// What is around a picture that does not cover the canvas (nil = black, or the colour of its layout).
    public var backdrop: ClipBackdrop?
    public var extras: [String: JSONValue]

    /// Speed clamped to the supported range; 1 when unset or invalid. A still has none.
    public var effectiveSpeed: Double { freeze == nil ? PlaybackSpeed.clamp(speed) : 1 }

    /// Everything but the footage and place matches, so two neighbours can become one clip. A transition between them
    /// does not count: it goes with the cut it was on. Nor do fades: `continues(into:)` looks at those.
    func hasSameSettings(as other: Self) -> Bool {
        crop == other.crop && freeze == other.freeze && includeAudio == other.includeAudio && extras == other.extras
            && pace == other.pace && adjust == other.adjust
            && videoGrade ?? true == other.videoGrade ?? true && zoomKeyframes == other.zoomKeyframes
            && highlights ?? [] == other.highlights ?? [] && stabilize == other.stabilize && punchIn == other.punchIn
            && hidden ?? false == other.hidden ?? false && transform ?? .init() == other.transform ?? .init()
            && orientation == other.orientation && backdrop == other.backdrop
    }

    public init(
        id: String, source: String, in: Double, out: Double, crop: Crop? = nil,
        extras: [String: JSONValue] = [:], outputStart: Double? = nil
    ) {
        self.init(id: id, source: source, in: `in`, out: out, crop: crop, extras: extras,
                  outputStart: outputStart, includeAudio: nil)
    }

    public init(
        id: String, source: String, in: Double, out: Double, crop: Crop? = nil,
        extras: [String: JSONValue] = [:], outputStart: Double? = nil, includeAudio: Bool?
    ) {
        self.id = id; self.source = source; self.in = `in`; self.out = out
        self.crop = crop; self.extras = extras
        self.outputStart = outputStart
        self.includeAudio = includeAudio
    }

    enum CodingKeys: String, ExtrasCodingKeys {
        case id, source, `in`, out, crop, outputStart, includeAudio, speed, adjust, videoGrade, zoomKeyframes, highlights, stabilize, punchIn, hidden, transition
        case transform, fades, rotation, flipX, flipY, freeze, ramp, backdrop
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        source = try c.decode(String.self, forKey: .source)
        self.in = try c.decode(Double.self, forKey: .in)
        out = try c.decode(Double.self, forKey: .out)
        outputStart = try c.decodeIfPresent(Double.self, forKey: .outputStart)
        includeAudio = try c.decodeIfPresent(Bool.self, forKey: .includeAudio)
        crop = try c.decodeIfPresent(Crop.self, forKey: .crop)
        speed = try c.decodeIfPresent(Double.self, forKey: .speed)
        adjust = try c.decodeIfPresent(ColorAdjust.self, forKey: .adjust)
        videoGrade = try c.decodeIfPresent(Bool.self, forKey: .videoGrade)
        zoomKeyframes = try c.decodeIfPresent([ZoomKeyframe].self, forKey: .zoomKeyframes)
        highlights = try c.decodeIfPresent([PictureHighlight].self, forKey: .highlights)
        stabilize = try c.decodeIfPresent(Stabilization.self, forKey: .stabilize)
        punchIn = try c.decodeIfPresent(PunchIn.self, forKey: .punchIn)
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden)
        transition = try c.decodeIfPresent(ClipTransition.self, forKey: .transition)
        transform = try c.decodeIfPresent(OverlayTransform.self, forKey: .transform)
        fades = try c.decodeIfPresent(ClipFades.self, forKey: .fades)
        rotation = try c.decodeIfPresent(Double.self, forKey: .rotation)
        flipX = try c.decodeIfPresent(Bool.self, forKey: .flipX)
        flipY = try c.decodeIfPresent(Bool.self, forKey: .flipY)
        freeze = try c.decodeIfPresent(Double.self, forKey: .freeze)
        ramp = try c.decodeIfPresent(SpeedRamp.self, forKey: .ramp)
        backdrop = try c.decodeIfPresent(ClipBackdrop.self, forKey: .backdrop)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(source, forKey: .source)
        try c.encode(self.in, forKey: .in)
        try c.encode(out, forKey: .out)
        try c.encodeIfPresent(outputStart, forKey: .outputStart)
        try c.encodeIfPresent(includeAudio, forKey: .includeAudio)
        try c.encodeIfPresent(crop, forKey: .crop)
        try c.encodeIfPresent(speed, forKey: .speed)
        try c.encodeIfPresent(adjust, forKey: .adjust)
        try c.encodeIfPresent(videoGrade, forKey: .videoGrade)
        try c.encodeIfPresent(zoomKeyframes, forKey: .zoomKeyframes)
        try c.encodeIfPresent(highlights, forKey: .highlights)
        try c.encodeIfPresent(stabilize, forKey: .stabilize)
        try c.encodeIfPresent(punchIn, forKey: .punchIn)
        try c.encodeIfPresent(hidden, forKey: .hidden)
        try c.encodeIfPresent(transition, forKey: .transition)
        try c.encodeIfPresent(transform, forKey: .transform)
        try c.encodeIfPresent(fades, forKey: .fades)
        try c.encodeIfPresent(rotation, forKey: .rotation)
        try c.encodeIfPresent(flipX, forKey: .flipX)
        try c.encodeIfPresent(flipY, forKey: .flipY)
        try c.encodeIfPresent(freeze, forKey: .freeze)
        try c.encodeIfPresent(ramp, forKey: .ramp)
        try c.encodeIfPresent(backdrop, forKey: .backdrop)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
