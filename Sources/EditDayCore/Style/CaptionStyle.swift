import Foundation

/// Caption look. Loaded from `EditDayGraphics/Resources/styles/<name>.json` (`captions` object).
/// Sizes are relative to the canvas so one style works for preview and export.
public struct CaptionStyle: Codable, Sendable, Equatable {
    public var font: String            // "SF Pro Rounded"
    public var weight: String          // "semibold"
    public var color: String           // "#FFFFFF"
    public var outlineColor: String    // "#000000"
    /// Outline width as a fraction of the font size.
    public var outlineWidth: Double
    /// Font size as a fraction of the canvas height.
    public var size: Double
    /// Vertical center of the caption as a fraction of the canvas height from the top.
    public var centerY: Double
    /// Max text width as a fraction of the canvas width (text shrinks to fit).
    public var maxWidth: Double
    public var box: Bool
    public var maxWords: Int
    public var maxChars: Int
    public var lowercase: Bool
    /// The word being said, how captions come in, and marked words. Nil = no highlight, no pop, the usual colors.
    /// Optional, so looks saved before these existed still load.
    public var highlight: CaptionHighlight?
    public var highlightColor: String?
    public var pop: CaptionPop?
    public var keywordColor: String?
    /// Language of the text drawn (`SpeechLanguage`), set while rendering, never by a look. Nil = English.
    /// It decides the shape of Chinese characters, which way a line runs and what a small letter is.
    public var language: String?

    public init(font: String = "SF Pro Rounded", weight: String = "semibold", color: String = "#FFFFFF",
                outlineColor: String = "#000000", outlineWidth: Double = 0.12, size: Double = 0.040,
                centerY: Double = 0.70, maxWidth: Double = 0.84, box: Bool = false, maxWords: Int = 3,
                maxChars: Int = 16, lowercase: Bool = false) {
        self.font = font; self.weight = weight; self.color = color; self.outlineColor = outlineColor
        self.outlineWidth = outlineWidth; self.size = size; self.centerY = centerY; self.maxWidth = maxWidth
        self.box = box; self.maxWords = maxWords; self.maxChars = maxChars; self.lowercase = lowercase
    }

    public static let `default` = CaptionStyle()
}

/// Audio mastering targets (PLAN §1): −14 LUFS integrated, ≤ −1 dBTP, never quieter than the input.
public struct AudioTarget: Codable, Sendable, Equatable {
    public var integratedLUFS: Double
    public var truePeakDBTP: Double
    /// Sound louder than the target is turned down to it: set when the user chose the loudness.
    public var turnsDown: Bool?
    public init(integratedLUFS: Double = -14, truePeakDBTP: Double = -1, turnsDown: Bool? = nil) {
        self.integratedLUFS = integratedLUFS; self.truePeakDBTP = truePeakDBTP; self.turnsDown = turnsDown
    }
    public static let `default` = AudioTarget()
}
