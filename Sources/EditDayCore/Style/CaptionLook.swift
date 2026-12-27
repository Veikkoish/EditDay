import Foundation

/// How the word being said stands out in its caption. An unknown kind (from a newer version) is kept and drawn as none.
public enum CaptionHighlight: OpenStringEnum {
    /// Off, also where the preset has one.
    case none
    /// The word takes the highlight color.
    case color
    /// A rounded box in the highlight color behind the word.
    case box
    case unknown(String)

    public static let known: [CaptionHighlight] = [.none, .color, .box]

    public init(rawValue: String) { self = Self.known.first { $0.rawValue == rawValue } ?? .unknown(rawValue) }

    public var rawValue: String {
        switch self {
        case .none: "none"
        case .color: "color"
        case .box: "box"
        case .unknown(let value): value
        }
    }

    public var isDrawn: Bool { self == .color || self == .box }
}

/// How a caption comes in. An unknown kind (from a newer version) is kept and drawn as none.
public enum CaptionPop: OpenStringEnum {
    case none
    /// The whole caption grows the last bit.
    case card
    /// Each word comes in when it is said, at the place it keeps.
    case word
    case unknown(String)

    public static let known: [CaptionPop] = [.none, .card, .word]

    public init(rawValue: String) { self = Self.known.first { $0.rawValue == rawValue } ?? .unknown(rawValue) }

    public var rawValue: String {
        switch self {
        case .none: "none"
        case .card: "card"
        case .word: "word"
        case .unknown(let value): value
        }
    }

    public var isDrawn: Bool { self == .card || self == .word }
}

/// What moves in the captions of a video. Nil on a timeline whose captions stand still.
public struct CaptionLook: Codable, Sendable, Equatable {
    public var highlight: CaptionHighlight
    public var pop: CaptionPop

    public init(highlight: CaptionHighlight = .none, pop: CaptionPop = .none) { self.highlight = highlight; self.pop = pop }

    /// Nil when nothing in `style` moves.
    public init?(_ style: CaptionStyle) {
        self.init(highlight: style.highlight ?? .none, pop: style.pop ?? .none)
        guard highlight.isDrawn || pop.isDrawn else { return nil }
    }
}

extension CaptionStyle {
    public static let defaultHighlightColor = "#FFE600"
    public static let defaultKeywordColor = "#3DD6FF"

    /// The highlight color; without one yellow, or white where the text is yellow already.
    public var highlightFill: String {
        highlightColor ?? (color.caseInsensitiveCompare(Self.defaultHighlightColor) == .orderedSame ? "#FFFFFF" : Self.defaultHighlightColor)
    }

    /// The color of keywords. Marking a word always shows, whatever the preset.
    public var keywordFill: String {
        keywordColor ?? (color.caseInsensitiveCompare(Self.defaultKeywordColor) == .orderedSame ? Self.defaultHighlightColor : Self.defaultKeywordColor)
    }
}
