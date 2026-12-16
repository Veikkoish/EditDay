import EditDayCore
import Foundation

public enum GraphicsError: Error, Sendable, Equatable {
    case styleNotFound(String)
    case styleInvalid(String, String)
    case rasterizationFailed(String)
}

/// Loads style presets from `Resources/styles/<name>.json` in the module bundle.
public enum StyleLoader {
    private struct File: Decodable {
        var captions: CaptionStyle
        var audio: AudioTarget
    }

    public static func load(name: String = "default") throws(GraphicsError) -> (caption: CaptionStyle, audio: AudioTarget) {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "styles") else {
            throw .styleNotFound(name)
        }
        do {
            let data = try Data(contentsOf: url)
            let file = try JSONDecoder().decode(File.self, from: data)
            return (file.captions, file.audio)
        } catch {
            throw .styleInvalid(name, String(describing: error))
        }
    }
}
