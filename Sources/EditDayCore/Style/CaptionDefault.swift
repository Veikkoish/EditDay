import Foundation

/// A reusable caption look for new projects.
public struct CaptionDefault: Codable, Sendable, Equatable {
    public var preset: String
    public var style: CaptionStyle

    public init(preset: String, style: CaptionStyle) {
        self.preset = preset
        self.style = style
    }

    public func apply(to project: inout Project) {
        project.style = preset
        project.captions.font = style.font
        project.captions.size = style.size
        project.captions.centerY = style.centerY
        project.captions.color = style.color
        project.captions.outlineColor = style.outlineColor
        project.captions.outlineWidth = style.outlineWidth
        project.captions.box = style.box
    }
}
