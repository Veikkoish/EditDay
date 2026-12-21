import Foundation

/// Where project sources live. Local implementation now; VidConvert (home server) later (ADR 0007).
public protocol MediaStore: Sendable {
    /// Brings `file` into `<projectDir>/media/` (symlink by default, copy if `copy`).
    /// Returns the project-relative path, e.g. `media/raw.mp4`.
    /// `progress` receives 0…1 while bytes are copied (not for a link or an instant clone).
    func importMedia(_ file: URL, intoProject projectDir: URL, copy: Bool,
                     progress: ((Double) -> Void)?) throws(MediaStoreError) -> String
}

extension MediaStore {
    public func importMedia(_ file: URL, intoProject projectDir: URL, copy: Bool) throws(MediaStoreError) -> String {
        try importMedia(file, intoProject: projectDir, copy: copy, progress: nil)
    }
}

public enum MediaStoreError: Error, Equatable, Sendable {
    case sourceMissing(path: String)
    case io(path: String, message: String)
}

/// Transcoding seam (proxies, normalization). Local ffmpeg/AVFoundation now; VidConvert later.
public protocol TranscodeService: Sendable {
    func transcode(_ input: URL, to output: URL, preset: String) async throws
}
