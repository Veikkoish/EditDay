import CryptoKit
import EditDayCore
import Foundation

public enum BlenderError: Error, Sendable, Equatable, CustomStringConvertible {
    case notInstalled
    /// Blender or a script stopped; the message is its own last words.
    case script(String)
    case frames(String)
    case encode(String)
    case cancelled

    public var description: String {
        switch self {
        case .notInstalled: "Blender is not installed (looked in /Applications and on PATH; set EDITDAY_BLENDER to use another copy)"
        case .script(let m): "Blender: \(m)"
        case .frames(let m): "Blender frames: \(m)"
        case .encode(let m): "cannot encode the Blender render: \(m)"
        case .cancelled: "Blender render cancelled"
        }
    }
}

/// The bundled scripts; each reads one JSON job and writes one JSON result.
public enum BlenderScript: String, Sendable, CaseIterable {
    case inspect, prepare, shot, build
}

/// Runs Blender without its window. The fake in the tests stands in for it, so `swift test` never needs Blender.
public protocol BlenderRendering: Sendable {
    /// `5.3.0`; nil when Blender is not installed. Part of every render's identity.
    var version: String? { get }
    /// Digest of the bundled scripts, the other half of that identity.
    var scriptsDigest: String { get }

    /// Runs `script` on `blend` (nil = an empty file) and returns what it wrote. `onFrame` gets the shot frame and the
    /// seconds it took, for each frame written. Cancelling the task stops Blender; finished frames stay on disk.
    func run(_ script: BlenderScript, blend: URL?, job: [String: JSONValue], log: URL?,
             onFrame: (@Sendable (Int, Double) -> Void)?) async throws(BlenderError) -> JSONValue
}

public enum BlenderScripts {
    public static let folder: URL? = Bundle.module.url(forResource: "blender", withExtension: nil)

    static let digest: String = {
        guard let folder, let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return "none" }
        var hasher = SHA256()
        for name in names.sorted() where name.hasSuffix(".py") {
            hasher.update(data: Data(name.utf8))
            if let data = try? Data(contentsOf: folder.appendingPathComponent(name)) { hasher.update(data: data) }
        }
        return hasher.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }()
}
