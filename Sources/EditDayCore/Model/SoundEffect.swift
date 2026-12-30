import Foundation

/// What makes an audio track a sound effect: it marks one moment, and stays on it when earlier footage is cut.
public struct SoundEffect: Codable, Equatable, Sendable {
    /// `SoundEffectKind`, or a word from a newer version or the user's own.
    public var kind: String
    /// The second of the recording that belongs on the moment: the hit of a click, the loudest point of a whoosh.
    public var lands: Double

    public init(kind: String, lands: Double) { self.kind = kind; self.lands = lands }
}

/// The sound effects of short videos, by what they are for. Each knows how to find one, and how it sits on its moment.
public enum SoundEffectKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case click, pop, whoosh, shutter, typing, marker, riser, hit, chime, glitch
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }

    /// What it is for, as in "For …".
    public var use: String {
        switch self {
        case .click: "text that appears"
        case .pop: "pictures and graphics that pop up"
        case .whoosh: "zooms, camera moves and moving transitions"
        case .shutter: "a cut to a photo or B-roll"
        case .typing: "search bars and typed text"
        case .marker: "circles, underlines and arrows"
        case .riser: "the seconds before a reveal"
        case .hit: "an important statement"
        case .chime: "a good result, a notification"
        case .glitch: "a digital or broken look"
        }
    }

    /// Short keywords: the catalogs match every word.
    public var query: String {
        switch self {
        case .click: "mouse click"
        case .shutter: "camera shutter"
        case .typing: "keyboard typing"
        case .hit: "impact hit"
        case .chime: "notification"
        case .glitch: "digital glitch"
        default: rawValue
        }
    }

    /// Words that name this kind in a title or file name.
    public var names: [String] {
        switch self {
        case .whoosh: ["whoosh", "woosh", "swoosh", "swish"]
        case .typing: ["typing", "keyboard", "keystrokes"]
        case .marker: ["marker", "scribble", "writing"]
        case .hit: ["hit", "impact", "punch", "boom"]
        case .chime: ["chime", "ding", "notification", "bell"]
        case .pop: ["pop", "blop"]
        case .riser: ["riser", "rise"]
        default: [rawValue]
        }
    }

    /// How long a good file of it is.
    public var idealSeconds: Double {
        switch self {
        case .click, .pop, .shutter: 0.3
        case .whoosh: 0.6
        case .hit, .chime, .glitch: 1
        case .marker, .typing: 4
        case .riser: 6
        }
    }

    /// Whether its loudest point belongs on the moment, instead of its start.
    public var landsOnPeak: Bool { self == .whoosh || self == .riser }
    /// The most that is heard before and after it lands.
    public var lead: Double { self == .riser ? 3 : self == .whoosh ? 0.8 : 0 }
    public var tail: Double {
        switch self {
        case .click, .pop, .shutter: 0.5
        case .whoosh, .glitch: 0.8
        case .riser: 0.4
        case .hit, .chime, .marker, .typing: 1.5
        }
    }
    /// A run of sounds (keys, strokes) rather than one.
    public var isRun: Bool { self == .typing || self == .marker || self == .glitch }

    /// Loudness against the voice, in dB. They stay under it.
    public var underVoice: Double {
        switch self {
        case .click, .pop, .shutter, .chime: -8
        case .whoosh, .glitch: -10
        case .typing, .marker, .riser: -12
        case .hit: -5
        }
    }

    /// The kind `text` names, if any.
    public init?(named text: String) {
        let word = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard let kind = Self.allCases.first(where: { $0.rawValue == word || $0.names.contains(word) }) else { return nil }
        self = kind
    }

    /// The best sound first: named after the kind, of a fitting length, no loops or music.
    public func ranked<Sound>(_ sounds: [Sound], title: (Sound) -> String, seconds: (Sound) -> Double) -> [Sound] {
        func score(_ sound: Sound) -> Double {
            let words = title(sound).lowercased().split { !$0.isLetter }.map(String.init)
            let named = words.contains { word in names.contains { word.hasPrefix($0) } }
            let wrong = words.contains { ["loop", "beat", "gun", "rifle", "music", "multiple", "various", "atmosphere", "toaster"].contains($0) }
            let length = seconds(sound)
            // Unknown lengths count as fitting; twice too long is worse than twice too short.
            let off = length > 0 ? log2(length / idealSeconds) : 0
            return (named ? 4 : 0) - (wrong ? 4 : 0) - (off > 0 ? off : -off / 2)
        }
        let scored = sounds.enumerated().map { (index: $0.offset, sound: $0.element, score: score($0.element)) }
        return scored.sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }.map(\.sound)
    }
}
