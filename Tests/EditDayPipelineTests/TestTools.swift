import Foundation

/// Absolute path of a command-line tool: `PATH` first, then the Homebrew prefixes.
func resolveTool(_ name: String) -> String? {
    let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
    return (pathDirs + ["/opt/homebrew/bin", "/usr/local/bin"])
        .map { URL(fileURLWithPath: $0).appendingPathComponent(name).path }
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}

/// ffmpeg for fixture generation (nil: ffmpeg-dependent tests are disabled).
let ffmpegPath: String? = resolveTool("ffmpeg")
let hasFFmpeg = ffmpegPath != nil
