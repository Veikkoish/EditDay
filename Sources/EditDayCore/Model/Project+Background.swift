import Foundation

/// Typed view of `project.background` (layout cutout). Unknown keys round-trip in `extras`; the stored value stays
/// `Project.background: JSONValue?`.
public struct ProjectBackground: Codable, Sendable, Equatable {
    /// Raw kind, so an unknown value does not fail to decode. See `knownKind`.
    public var kind: String
    /// Project-relative file. For motion: the last rendered `assets/motion/<hash>.mov`, nil before the first render.
    public var asset: String?
    public var crop: NormalizedRect?
    public var motion: Motion?
    public var extras: [String: JSONValue]

    public var knownKind: RenderTimeline.Background.Kind? { RenderTimeline.Background.Kind(rawValue: kind) }

    public init(kind: RenderTimeline.Background.Kind, asset: String? = nil, crop: NormalizedRect? = nil,
                motion: Motion? = nil, extras: [String: JSONValue] = [:]) {
        self.kind = kind.rawValue; self.asset = asset; self.crop = crop; self.motion = motion; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys {
        case kind, asset, crop, motion
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        asset = try c.decodeIfPresent(String.self, forKey: .asset)
        crop = try c.decodeIfPresent(NormalizedRect.self, forKey: .crop)
        motion = try c.decodeIfPresent(Motion.self, forKey: .motion)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(asset, forKey: .asset)
        try c.encodeIfPresent(crop, forKey: .crop)
        try c.encodeIfPresent(motion, forKey: .motion)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }

    public struct Motion: Codable, Sendable, Equatable {
        public static let defaultLoopSeconds = 8.0

        public var template: String
        /// Template values (validated against the template's params schema).
        public var params: [String: JSONValue]
        public var loopSeconds: Double
        public var extras: [String: JSONValue]

        public init(template: String, params: [String: JSONValue] = [:],
                    loopSeconds: Double = Motion.defaultLoopSeconds, extras: [String: JSONValue] = [:]) {
            self.template = template; self.params = params; self.loopSeconds = loopSeconds; self.extras = extras
        }

        enum CodingKeys: String, ExtrasCodingKeys {
            case template, params, loopSeconds
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            template = try c.decode(String.self, forKey: .template)
            params = try c.decodeIfPresent([String: JSONValue].self, forKey: .params) ?? [:]
            loopSeconds = try c.decodeIfPresent(Double.self, forKey: .loopSeconds) ?? Self.defaultLoopSeconds
            extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(template, forKey: .template)
            try c.encode(params, forKey: .params)
            try c.encode(loopSeconds, forKey: .loopSeconds)
            try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
        }
    }
}

extension Project {
    /// `background` as a typed value; nil when absent, null, or not shaped like a background.
    public var typedBackground: ProjectBackground? {
        get {
            guard let background, let data = try? JSONEncoder().encode(background) else { return nil }
            return try? JSONDecoder().decode(ProjectBackground.self, from: data)
        }
        set {
            guard let newValue, let data = try? JSONEncoder().encode(newValue) else {
                background = nil
                return
            }
            background = try? JSONDecoder().decode(JSONValue.self, from: data)
        }
    }
}
