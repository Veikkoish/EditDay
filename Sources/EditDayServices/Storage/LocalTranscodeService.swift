import Foundation

public enum TranscodeError: Error, Equatable, Sendable {
    case notImplemented
}

/// Stub; Phase 3 implements local transcoding.
public struct LocalTranscodeService: TranscodeService {
    public init() {}

    public func transcode(_ input: URL, to output: URL, preset: String) async throws {
        throw TranscodeError.notImplemented
    }
}
