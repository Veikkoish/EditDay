import Foundation

/// A reusable caption look for new projects.
public struct CaptionDefault: Codable, Sendable, Equatable {
    public var preset: String
    public var style: CaptionStyle
    /// Camera sound level that some saved looks carry. A level saved in Settings (`CameraSoundDefault`) wins over it.
    public var cameraGainDB: Double?

    public init(preset: String, style: CaptionStyle, cameraGainDB: Double? = nil) {
        self.preset = preset
        self.style = style
        self.cameraGainDB = cameraGainDB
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
        project.captions.highlight = style.highlight
        project.captions.highlightColor = style.highlightColor
        project.captions.pop = style.pop
        project.captions.keywordColor = style.keywordColor
        if let cameraGainDB { CameraSoundDefault.apply(cameraGainDB, to: &project) }
    }
}
