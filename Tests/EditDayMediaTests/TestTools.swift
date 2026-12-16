import Foundation

/// ffmpeg resolved via PATH, then the usual Homebrew locations; nil when not installed (tests skip).
let testFFmpeg: String? = {
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    let dirs = path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
    return dirs.map { ($0 as NSString).appendingPathComponent("ffmpeg") }
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}()
