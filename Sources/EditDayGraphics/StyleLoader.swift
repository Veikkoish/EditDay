import EditDayCore
import Foundation

public enum GraphicsError: Error, Sendable, Equatable {
    case styleNotFound(String)
    case styleInvalid(String, String)
    case rasterizationFailed(String)
}

/// Loads style presets from `Resources/styles/<name>.json` in the module bundle.
public enum StyleLoader {
    /// A selectable caption look: `id` is the style file name (stored in `Project.style`).
    public struct Preset: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public let style: CaptionStyle
        public var isAnimated: Bool { CaptionLook(style) != nil }
    }

    /// File names of the selectable presets, in gallery order. `default` stays loadable but is not offered.
    public static let presetIDs = ["clean", "bold-box", "outline", "lowercase-soft", "big-center"] + animatedIDs
    /// The ones that follow the voice.
    static let animatedIDs = ["spoken-word", "word-box", "word-by-word", "keywords"]

    /// The caption presets in gallery order. A preset that fails to load is skipped (tests assert all decode).
    public static var presets: [Preset] {
        presetIDs.compactMap { id in
            guard let file = try? read(id) else { return nil }
            return Preset(id: id, name: file.name ?? id, style: file.captions)
        }
    }

    private struct File: Decodable {
        var name: String?
        var captions: CaptionStyle
        var audio: AudioTarget
    }

    public static func load(name: String = "default") throws(GraphicsError) -> (caption: CaptionStyle, audio: AudioTarget) {
        let file = try read(name)
        return (file.captions, file.audio)
    }

    private static func read(_ name: String) throws(GraphicsError) -> File {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "styles") else {
            throw .styleNotFound(name)
        }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(File.self, from: data)
        } catch {
            throw .styleInvalid(name, String(describing: error))
        }
    }
}
