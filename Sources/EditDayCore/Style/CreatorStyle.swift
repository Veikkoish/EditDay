import Foundation

/// The parts of a style, each of which can be left out when it is applied. In the order they are applied.
public enum StylePart: String, Codable, CaseIterable, Sendable, Hashable {
    case pacing, format, framing, transitions, captions, overlays, color, audio

    public var title: String {
        switch self {
        case .pacing: "Pacing"
        case .format: "Shape and frame rate"
        case .framing: "Framing"
        case .transitions: "Transitions"
        case .captions: "Captions"
        case .overlays: "Overlay animations"
        case .color: "Color"
        case .audio: "Audio"
        }
    }
}

/// How somebody edits, taken from a finished video: rules only, never clips, times, words or media (ADR 0060). One JSON file
/// each, on its own. A part that is nil was not clear from the video. Unknown JSON fields are kept in `extras`.
public struct CreatorStyle: Codable, Sendable, Equatable, Identifiable {
    public static let currentVersion = 1

    public var version: Int
    public var name: String
    public var parts: StyleParts
    public var extras: [String: JSONValue]

    public var id: String { Self.slug(name) }

    public init(name: String, parts: StyleParts = StyleParts()) {
        version = Self.currentVersion; self.name = name; self.parts = parts; extras = [:]
    }

    /// The name of its file, and how it is found whatever the case.
    public static func slug(_ name: String) -> String { ColorLook.slug(name) }

    enum CodingKeys: String, ExtrasCodingKeys { case version, name, parts }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        name = try c.decode(String.self, forKey: .name)
        parts = try c.decodeIfPresent(StyleParts.self, forKey: .parts) ?? StyleParts()
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(name, forKey: .name)
        try c.encode(parts, forKey: .parts)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}

public struct StyleParts: Codable, Sendable, Equatable {
    public var pacing: StylePacing?
    public var format: StyleFormat?
    public var framing: StyleFraming?
    public var transitions: StyleTransitions?
    /// The whole look, its height as in a 9:16 video.
    public var captions: CaptionDefault?
    public var overlays: StyleOverlays?
    /// `Project.grade`, as it is.
    public var color: ColorAdjust?
    public var audio: StyleAudio?
    public var extras: [String: JSONValue] = [:]

    public init() {}

    /// What the style says something about.
    public var known: Set<StylePart> {
        var out = Set<StylePart>()
        if pacing != nil { out.insert(.pacing) }
        if format != nil { out.insert(.format) }
        if framing != nil { out.insert(.framing) }
        if transitions != nil { out.insert(.transitions) }
        if captions != nil { out.insert(.captions) }
        if overlays != nil { out.insert(.overlays) }
        if color != nil { out.insert(.color) }
        if audio != nil { out.insert(.audio) }
        return out
    }

    enum CodingKeys: String, ExtrasCodingKeys { case pacing, format, framing, transitions, captions, overlays, color, audio }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pacing = try c.decodeIfPresent(StylePacing.self, forKey: .pacing)
        format = try c.decodeIfPresent(StyleFormat.self, forKey: .format)
        framing = try c.decodeIfPresent(StyleFraming.self, forKey: .framing)
        transitions = try c.decodeIfPresent(StyleTransitions.self, forKey: .transitions)
        captions = try c.decodeIfPresent(CaptionDefault.self, forKey: .captions)
        overlays = try c.decodeIfPresent(StyleOverlays.self, forKey: .overlays)
        color = try c.decodeIfPresent(ColorAdjust.self, forKey: .color)
        audio = try c.decodeIfPresent(StyleAudio.self, forKey: .audio)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(pacing, forKey: .pacing)
        try c.encodeIfPresent(format, forKey: .format)
        try c.encodeIfPresent(framing, forKey: .framing)
        try c.encodeIfPresent(transitions, forKey: .transitions)
        try c.encodeIfPresent(captions, forKey: .captions)
        try c.encodeIfPresent(overlays, forKey: .overlays)
        try c.encodeIfPresent(color, forKey: .color)
        try c.encodeIfPresent(audio, forKey: .audio)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
