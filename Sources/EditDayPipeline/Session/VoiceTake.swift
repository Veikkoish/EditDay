import EditDayMedia
import Foundation

/// The segments of one voice-over take, recorded between pauses. A later segment replaces whatever
/// earlier audio it overlaps (punch-in), so the take is the pieces that remain audible.
public struct VoiceTake: Equatable, Sendable {
    public private(set) var pieces: [AudioStitchPiece] = []
    public private(set) var files: [URL] = []

    public init() {}

    public var isEmpty: Bool { pieces.isEmpty }
    /// Project time the take starts at.
    public var start: Double? { pieces.map(\.start).min() }
    /// Project time the take ends at: where Resume continues.
    public var end: Double? { pieces.map(\.end).max() }

    /// Adds a recorded file at `start`; it overwrites the earlier take where they overlap.
    public mutating func add(file: URL, start: Double, duration: Double) {
        files.append(file)
        guard duration > 0.001 else { return }
        let end = start + duration
        var kept: [AudioStitchPiece] = []
        for piece in pieces {
            if piece.start < start {
                let length = min(piece.end, start) - piece.start
                if length > 0.001 { kept.append(.init(file: piece.file, sourceStart: piece.sourceStart, start: piece.start, duration: length)) }
            }
            if piece.end > end {
                let from = max(piece.start, end)
                let length = piece.end - from
                if length > 0.001 {
                    kept.append(.init(file: piece.file, sourceStart: piece.sourceStart + (from - piece.start), start: from, duration: length))
                }
            }
        }
        kept.append(.init(file: file, sourceStart: 0, start: start, duration: duration))
        pieces = kept.sorted { $0.start < $1.start }
    }

    /// One whole file with nothing cut: it can be saved as-is without stitching.
    public var singleWholeFile: URL? {
        guard pieces.count == 1, let piece = pieces.first, piece.sourceStart == 0 else { return nil }
        return piece.file
    }
}
