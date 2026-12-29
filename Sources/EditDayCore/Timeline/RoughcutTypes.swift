import Foundation

/// Tuning for `Roughcut.plan`. Defaults follow PLAN §1 "light cutting": calm pacing, meaningful pauses kept.
public struct RoughcutOptions: Sendable, Equatable {
    /// Kept before each speech start (s).
    public var padBefore: Double
    /// Kept after each speech end (s).
    public var padAfter: Double
    /// Gaps between words up to this long are never touched (s).
    public var maxGap: Double
    /// A removed gap shrinks to this much kept pause (padAfter + padBefore, scaled to fit) (s).
    public var keepGap: Double
    /// Silence removals shorter than this are skipped (s).
    public var minCut: Double
    /// Fraction of a long gap that detected silences must cover before it may be removed (when silences are given).
    public var silenceCoverage: Double
    /// Max distance between the earlier and the later copy of a repeated phrase (s).
    public var retakeWindow: Double
    /// A pause after the abandoned attempt longer than this is a break signal (s).
    public var retakePause: Double
    /// Decides which words mean that someone starts again.
    public var language: SpeechLanguage

    public init(padBefore: Double = 0.10, padAfter: Double = 0.15, maxGap: Double = 0.6, keepGap: Double = 0.25,
                minCut: Double = 0.4, silenceCoverage: Double = 0.6, retakeWindow: Double = 20, retakePause: Double = 0.4,
                language: SpeechLanguage = .english) {
        self.padBefore = padBefore; self.padAfter = padAfter; self.maxGap = maxGap; self.keepGap = keepGap
        self.minCut = minCut; self.silenceCoverage = silenceCoverage; self.retakeWindow = retakeWindow
        self.retakePause = retakePause; self.language = language
    }

    public static let `default` = RoughcutOptions()
}

public enum RemovalReason: String, Codable, Sendable, Equatable {
    case head, tail, silence, retake
}

/// A removed source range (source time).
public struct Removal: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var reason: RemovalReason
    public init(start: Double, end: Double, reason: RemovalReason) { self.start = start; self.end = end; self.reason = reason }
    public var duration: Double { end - start }
}

/// A detected retake: `droppedWords` (abandoned attempt) is removed, `keptWords` is the repeat that stays.
public struct RetakeInfo: Codable, Sendable, Equatable {
    public var droppedWords: ClosedRange<Int>
    public var keptWords: ClosedRange<Int>
    public init(droppedWords: ClosedRange<Int>, keptWords: ClosedRange<Int>) {
        self.droppedWords = droppedWords; self.keptWords = keptWords
    }
}

public struct RoughcutResult: Sendable, Equatable {
    public var cuts: [Cut]
    public var removed: [Removal]
    public var keptDuration: Double
    public var removedDuration: Double
    public var retakes: [RetakeInfo]
    /// The silence detector returned nothing although the words have long gaps; word timing decided instead.
    public var silenceDetectorUnreliable: Bool

    /// Removed seconds per reason.
    public func removedDuration(_ reason: RemovalReason) -> Double {
        removed.filter { $0.reason == reason }.reduce(0) { $0 + $1.duration }
    }
}
