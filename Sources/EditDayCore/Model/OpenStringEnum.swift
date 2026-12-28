import Foundation

/// A string enum whose unknown values round-trip unchanged.
public protocol OpenStringEnum: RawRepresentable, Codable, Sendable, Hashable, CustomStringConvertible
where RawValue == String {
    init(rawValue: String)
}

extension OpenStringEnum {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }
}

/// Project layout. Known: `ab-roll` (default), `cutout`; may grow (split, pip…).
public enum LayoutKind: OpenStringEnum {
    case abRoll
    case cutout
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "ab-roll": self = .abRoll
        case "cutout": self = .cutout
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .abRoll: "ab-roll"
        case .cutout: "cutout"
        case .unknown(let value): value
        }
    }
}

/// Source role. Known: `talent`, `broll`, `other`.
public enum SourceRole: OpenStringEnum {
    case talent
    case broll
    case other
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "talent": self = .talent
        case "broll": self = .broll
        case "other": self = .other
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .talent: "talent"
        case .broll: "broll"
        case .other: "other"
        case .unknown(let value): value
        }
    }
}

/// Where a cutaway sits on screen. Known: `full`, `top`, `bottom`, `pip`.
public enum CutawayPlacement: OpenStringEnum {
    case full
    case top
    case bottom
    case left
    case right
    case pip
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "full": self = .full
        case "top": self = .top
        case "bottom": self = .bottom
        case "left": self = .left
        case "right": self = .right
        case "pip": self = .pip
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .full: "full"
        case .top: "top"
        case .bottom: "bottom"
        case .left: "left"
        case .right: "right"
        case .pip: "pip"
        case .unknown(let value): value
        }
    }
}

/// What a cutaway shows. Known: `photo`, `video`, `motion`, `text`.
public enum CutawayKind: OpenStringEnum {
    case photo
    case video
    case motion
    case text
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "photo": self = .photo
        case "video": self = .video
        case "motion": self = .motion
        case "text": self = .text
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .photo: "photo"
        case .video: "video"
        case .motion: "motion"
        case .text: "text"
        case .unknown(let value): value
        }
    }
}
