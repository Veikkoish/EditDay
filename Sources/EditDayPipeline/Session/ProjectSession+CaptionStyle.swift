import EditDayCore
import EditDayGraphics
import Foundation

/// A caption look change: an optional preset (replaces the whole look, clearing earlier overrides) followed by
/// per-project overrides. Nil fields are left alone.
public struct CaptionStyleEdit: Sendable, Equatable {
    public var preset: String?
    public var size: Double?
    public var centerY: Double?
    public var font: String?
    public var color: String?
    public var outlineColor: String?
    public var outlineWidth: Double?
    public var box: Bool?
    /// The word being said; `.none` turns off the one of the preset.
    public var highlight: CaptionHighlight?
    public var highlightColor: String?
    public var pop: CaptionPop?
    public var keywordColor: String?

    public init(preset: String? = nil, size: Double? = nil, centerY: Double? = nil, font: String? = nil,
                color: String? = nil, outlineColor: String? = nil, outlineWidth: Double? = nil, box: Bool? = nil,
                highlight: CaptionHighlight? = nil, highlightColor: String? = nil, pop: CaptionPop? = nil, keywordColor: String? = nil) {
        self.preset = preset; self.size = size; self.centerY = centerY; self.font = font; self.color = color
        self.outlineColor = outlineColor; self.outlineWidth = outlineWidth; self.box = box
        self.highlight = highlight; self.highlightColor = highlightColor; self.pop = pop; self.keywordColor = keywordColor
    }
}

extension ProjectSession {
    /// Restyles every caption as one history version, strict on `base` (version + digest, ADR 0018/0021).
    /// Throws `.unknownFont` for a font `isInstalled` rejects, `.graphics(.styleNotFound)` for an unknown preset and
    /// `.user` for a malformed color; nothing is written then.
    @discardableResult
    public func setCaptionStyle(
        _ edit: CaptionStyleEdit, base: EditBase,
        isInstalled: @escaping @Sendable (String) -> Bool = CaptionFonts.isInstalled
    ) async throws(PipelineError) -> ProjectSnapshot {
        try Self.validate(edit, isInstalled: isInstalled)
        return try await self.edit(command: "caption-style", expected: base) { project, _ throws(PipelineError) in
            if let preset = edit.preset {
                project.style = preset
                project.captions.size = nil; project.captions.centerY = nil; project.captions.font = nil
                project.captions.color = nil; project.captions.outlineColor = nil
                project.captions.outlineWidth = nil; project.captions.box = nil
                project.captions.highlight = nil; project.captions.highlightColor = nil
                project.captions.pop = nil; project.captions.keywordColor = nil
            }
            if let size = edit.size { project.captions.size = size }
            if let centerY = edit.centerY { project.captions.centerY = centerY }
            if let font = edit.font { project.captions.font = font }
            if let color = edit.color { project.captions.color = color }
            if let color = edit.outlineColor { project.captions.outlineColor = color }
            if let width = edit.outlineWidth { project.captions.outlineWidth = width }
            if let box = edit.box { project.captions.box = box }
            if let highlight = edit.highlight { project.captions.highlight = highlight }
            if let color = edit.highlightColor { project.captions.highlightColor = color }
            if let pop = edit.pop { project.captions.pop = pop }
            if let color = edit.keywordColor { project.captions.keywordColor = color }
            return edit.preset.map { "caption style: preset \($0)" } ?? "caption style"
        }
    }

    static func validate(_ edit: CaptionStyleEdit, isInstalled: (String) -> Bool) throws(PipelineError) {
        if let preset = edit.preset {
            do { _ = try StyleLoader.load(name: preset) } catch { throw .graphics(error) }
        }
        if let font = edit.font, !isInstalled(font) { throw .unknownFont(font) }
        for hex in [edit.color, edit.outlineColor, edit.highlightColor, edit.keywordColor].compactMap({ $0 }) where !isHex(hex) {
            throw .user("\"\(hex)\" is not a color (use #RRGGBB).")
        }
        if case .unknown(let kind) = edit.highlight { throw .user("no caption highlight \"\(kind)\" (use none, color or box).") }
        if case .unknown(let kind) = edit.pop { throw .user("no caption pop \"\(kind)\" (use none, card or word).") }
        for (name, value) in [("size", edit.size), ("height", edit.centerY), ("outline", edit.outlineWidth)] {
            if let value, !value.isFinite { throw .user("caption \(name) must be a number.") }
        }
    }

    private static func isHex(_ s: String) -> Bool {
        let digits = s.hasPrefix("#") ? s.dropFirst() : Substring(s)
        return (digits.count == 6 || digits.count == 8) && digits.allSatisfy(\.isHexDigit)
    }
}
