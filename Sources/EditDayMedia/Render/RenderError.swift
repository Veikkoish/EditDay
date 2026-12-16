import Foundation

/// Errors from the render path (composition, compositor, export). Kept separate from `MediaError`
/// because the Pipeline maps `MediaError` exhaustively.
public enum RenderError: Error, Equatable, Sendable {
    /// A segment names a source id that is not in `sources`.
    case missingSource(id: String)
    /// A source could not be opened or has no video track.
    case unreadableSource(path: String, message: String)
    /// The timeline cannot be turned into a composition (empty, bad times, insert failure).
    case invalidTimeline(String)
    /// AVAssetReader setup or decode failure.
    case reader(String)
    /// AVAssetWriter setup or encode failure.
    case writer(path: String, message: String)
    /// The composed audio is too large to process in memory (see `AudioPass.maxInMemoryBytes`).
    case audioTooLong(seconds: Double)
    case cancelled
}
