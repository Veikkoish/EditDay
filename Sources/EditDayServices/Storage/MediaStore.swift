import Foundation

/// Where project sources live. Local implementation now; VidConvert (home server) later (ADR 0007).
public protocol MediaStore: Sendable {
    /// Brings `file` into `<projectDir>/media/` (symlink by default, copy if `copy`).
    /// Returns the project-relative path, e.g. `media/raw.mp4`.
    func importMedia(_ file: URL, intoProject projectDir: URL, copy: Bool) throws(MediaStoreError) -> String
}

public enum MediaStoreError: Error, Equatable, Sendable {
    case sourceMissing(path: String)
    case io(path: String, message: String)
}

/// Transcoding seam (proxies, normalization). Local ffmpeg/AVFoundation now; VidConvert later.
public protocol TranscodeService: Sendable {
    func transcode(_ input: URL, to output: URL, preset: String) async throws
}
