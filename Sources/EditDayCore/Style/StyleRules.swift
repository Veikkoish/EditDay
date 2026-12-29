import Foundation

/// How tightly pauses are cut, in seconds of the recording. Unknown JSON fields are kept in `extras`.
public struct StylePacing: Codable, Sendable, Equatable {
    /// Kept before speech starts and after it stops, where something was cut out.
    public var before: Double
    public var after: Double
    /// Pauses up to this long are left in.
    public var longestPause: Double
    /// How long clips are, in the middle. Only shown: how long a clip gets follows from what is said.
    public var clipSeconds: Double?
    public var extras: [String: JSONValue] = [:]

    public static let edge = 0.02...0.6, pause = 0.1...3.0

    public init(before: Double, after: Double, longestPause: Double, clipSeconds: Double? = nil) {
        self.before = before; self.after = after; self.longestPause = longestPause; self.clipSeconds = clipSeconds
    }

    /// `options` with this pacing. What is a retake, and in which language, stays.
    public func applied(to options: RoughcutOptions) -> RoughcutOptions {
        func within(_ v: Double, _ range: ClosedRange<Double>, _ other: Double) -> Double {
            v.isFinite ? min(range.upperBound, max(range.lowerBound, v)) : other
        }
        var out = options
        out.padBefore = within(before, Self.edge, options.padBefore)
        out.padAfter = within(after, Self.edge, options.padAfter)
        out.keepGap = out.padBefore + out.padAfter
        out.maxGap = max(out.keepGap, within(longestPause, Self.pause, options.maxGap))
        // Else a pause just over the longest would stay because little of it goes.
        out.minCut = min(options.minCut, max(0.05, out.maxGap - out.keepGap))
        return out
    }

    enum CodingKeys: String, ExtrasCodingKeys { case before, after, longestPause, clipSeconds }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), usual = RoughcutOptions.default
        before = try c.decodeIfPresent(Double.self, forKey: .before) ?? usual.padBefore
        after = try c.decodeIfPresent(Double.self, forKey: .after) ?? usual.padAfter
        longestPause = try c.decodeIfPresent(Double.self, forKey: .longestPause) ?? usual.maxGap
        clipSeconds = try c.decodeIfPresent(Double.self, forKey: .clipSeconds)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(before, forKey: .before)
        try c.encode(after, forKey: .after)
        try c.encode(longestPause, forKey: .longestPause)
        try c.encodeIfPresent(clipSeconds, forKey: .clipSeconds)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}

public struct StyleFormat: Codable, Sendable, Equatable {
    /// `CanvasShape`; nil for a size of its own.
    public var shape: String?
    public var fps: Double?
    public var extras: [String: JSONValue] = [:]

    public init(_ format: Format) { shape = format.shape?.rawValue; fps = format.rate?.rawValue }

    public var edit: FormatEdit { FormatEdit(shape: shape.flatMap(CanvasShape.init(rawValue:)), rate: fps.flatMap(FrameRate.init(rawValue:))) }

    enum CodingKeys: String, ExtrasCodingKeys { case shape, fps }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shape = try c.decodeIfPresent(String.self, forKey: .shape)
        fps = try c.decodeIfPresent(Double.self, forKey: .fps)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(shape, forKey: .shape)
        try c.encodeIfPresent(fps, forKey: .fps)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}

/// How V1 clips lie in the frame. Unknown words (from a newer version) are kept and do nothing.
public struct StyleFraming: Codable, Sendable, Equatable {
    public static let middle = "middle", face = "face", fit = "fit"
    public static let alternate = "alternate", all = "all", none = "none"

    /// What footage of another shape than the video shows: its `middle`, the speaker's `face`, or `fit` = the whole picture.
    public var picture: String?
    /// Around a picture that is shown whole; nil = black.
    public var backdrop: ClipBackdrop?
    /// How large clips are, when most of them are not full size.
    public var scale: Double?
    /// Which clips go closer: `alternate` = every other jump cut, `all`, or `none`.
    public var punchIn: String?
    public var punchInScale: Double?
    public var extras: [String: JSONValue] = [:]

    public init() {}

    enum CodingKeys: String, ExtrasCodingKeys { case picture, backdrop, scale, punchIn, punchInScale }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        picture = try c.decodeIfPresent(String.self, forKey: .picture)
        backdrop = try c.decodeIfPresent(ClipBackdrop.self, forKey: .backdrop)
        scale = try c.decodeIfPresent(Double.self, forKey: .scale)
        punchIn = try c.decodeIfPresent(String.self, forKey: .punchIn)
        punchInScale = try c.decodeIfPresent(Double.self, forKey: .punchInScale)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(picture, forKey: .picture)
        try c.encodeIfPresent(backdrop, forKey: .backdrop)
        try c.encodeIfPresent(scale, forKey: .scale)
        try c.encodeIfPresent(punchIn, forKey: .punchIn)
        try c.encodeIfPresent(punchInScale, forKey: .punchInScale)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}

public struct StyleTransitions: Codable, Sendable, Equatable {
    /// 0 = plain cuts, 1 = at every join, 3 = at every third.
    public var every: Int
    public var transition: ClipTransition?
    public var extras: [String: JSONValue] = [:]

    public init(every: Int, transition: ClipTransition? = nil) { self.every = every; self.transition = transition }

    enum CodingKeys: String, ExtrasCodingKeys { case every, transition }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        every = try c.decodeIfPresent(Int.self, forKey: .every) ?? 0
        transition = try c.decodeIfPresent(ClipTransition.self, forKey: .transition)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(every, forKey: .every)
        try c.encodeIfPresent(transition, forKey: .transition)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}

/// How photos, videos and graphics over the speaker come and go.
public struct StyleOverlays: Codable, Sendable, Equatable {
    public var animateIn: OverlayAnimation?
    public var animateOut: OverlayAnimation?
    public var fades: ClipFades?
    public var extras: [String: JSONValue] = [:]

    public init(animateIn: OverlayAnimation? = nil, animateOut: OverlayAnimation? = nil, fades: ClipFades? = nil) {
        self.animateIn = animateIn; self.animateOut = animateOut; self.fades = fades
    }

    enum CodingKeys: String, ExtrasCodingKeys { case animateIn, animateOut, fades }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        animateIn = try c.decodeIfPresent(OverlayAnimation.self, forKey: .animateIn)
        animateOut = try c.decodeIfPresent(OverlayAnimation.self, forKey: .animateOut)
        fades = try c.decodeIfPresent(ClipFades.self, forKey: .fades)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(animateIn, forKey: .animateIn)
        try c.encodeIfPresent(animateOut, forKey: .animateOut)
        try c.encodeIfPresent(fades, forKey: .fades)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}

public struct StyleAudio: Codable, Sendable, Equatable {
    /// The project's sound settings as a whole, so that new ones come along by themselves. Never with tracks, and never with the
    /// camera muted: that is because another recording has the voice in that one video.
    public private(set) var mix: ProjectAudio
    /// How far music goes down under speech; nil when it did not.
    public var duck: AudioDuck?
    /// Settings of the mix this version does not know.
    var unknownMix: [String: JSONValue] = [:]
    public var extras: [String: JSONValue] = [:]

    public init(mix: ProjectAudio, duck: AudioDuck? = nil) { self.mix = Self.bare(mix); self.duck = duck }

    private static func bare(_ mix: ProjectAudio) -> ProjectAudio {
        var mix = mix
        mix.tracks = []
        mix.camera.muted = false
        // The file can be written by hand or by somebody else; the mixer refuses every change of a mix that is out of range.
        mix.camera.gainDB = mix.camera.gainDB.isFinite ? min(0, max(-60, mix.camera.gainDB)) : 0
        let loudness = ProjectAudio.loudnessRange
        mix.loudness = mix.loudness.flatMap { $0.isFinite ? min(loudness.upperBound, max(loudness.lowerBound, $0)) : nil }
        mix.voiceEnhance = VoiceEnhance.stored(mix.voiceEnhance)
        return mix
    }

    public var isEmpty: Bool { mix == ProjectAudio() && duck == nil && unknownMix.isEmpty && extras.isEmpty }

    /// `old` with these settings; its tracks stay, and so does whether the camera is heard.
    public func applied(to old: ProjectAudio?) -> ProjectAudio {
        var out = mix
        out.tracks = old?.tracks ?? []
        out.camera.muted = old?.camera.muted ?? false
        return out
    }

    enum CodingKeys: String, ExtrasCodingKeys { case mix, duck }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fields = try c.decodeIfPresent(JSONValue.self, forKey: .mix)?.objectValue ?? [:]
        // Written by hand, or by a version that says less.
        let whole = try Self.fields(ProjectAudio()).merging(fields) { $1 }
        mix = Self.bare(try JSONDecoder().decode(ProjectAudio.self, from: JSONEncoder().encode(whole)))
        unknownMix = try fields.filter { try Self.fields(mix)[$0.key] == nil }
        duck = try c.decodeIfPresent(AudioDuck.self, forKey: .duck)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        var fields = try Self.fields(mix).merging(unknownMix) { known, _ in known }
        fields["tracks"] = nil
        try c.encode(fields, forKey: .mix)
        try c.encodeIfPresent(duck, forKey: .duck)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }

    private static func fields(_ mix: ProjectAudio) throws -> [String: JSONValue] {
        try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(mix))
    }
}
