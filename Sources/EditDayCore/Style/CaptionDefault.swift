import Foundation

/// A reusable caption look for new projects.
public struct CaptionDefault: Codable, Sendable, Equatable {
    public var preset: String
    public var style: CaptionStyle
    /// Optional creator audio default: camera-audio gain in dB for new projects. Absent in older saved defaults.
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
        if let gain = cameraGainDB, gain.isFinite {
            var mix = project.audioMix ?? ProjectAudio()
            mix.camera.gainDB = min(0, max(-60, gain))
            project.audioMix = mix
        }
    }
}
