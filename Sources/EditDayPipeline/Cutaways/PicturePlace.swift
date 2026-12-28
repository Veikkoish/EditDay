import EditDayCore
import Foundation

/// Where a found picture goes. Chosen with a click, used when its download is done; the project may have changed meanwhile.
public enum PicturePlace: Sendable, Equatable {
    /// `source`: the footage shown there, nil over a gap or inserted picture.
    case playhead(Double, source: SourcePoint?)
    case words(ClosedRange<Int>, digest: String?)
    case replace(id: String, asset: String?)

    public struct SourcePoint: Sendable, Equatable {
        public var id: String
        public var time: Double
    }

    public static func playhead(_ time: Double, in content: SessionContent) -> PicturePlace {
        .playhead(time, source: content.map.sourceTime(forOutput: time).map { SourcePoint(id: $0.sourceId, time: $0.time) })
    }

    /// The same place in the project as it is now, or why it is gone.
    public func now(in content: SessionContent) throws(PipelineError) -> PicturePlace {
        switch self {
        case .playhead(let time, let source):
            guard let source else { return self }
            // Footage can play more than once: the place nearest to the one clicked.
            let times = content.map.entries.filter { !$0.isFrozen && $0.sourceId == source.id && source.time >= $0.sourceIn - 0.001 && source.time <= $0.sourceOut + 0.001 }
                .map { $0.output(atSource: source.time) }
            guard let nearest = times.min(by: { abs($0 - time) < abs($1 - time) }) else {
                throw .user("The place you chose was cut while the picture downloaded. Add it again where you want it.")
            }
            return .playhead(nearest, source: source)
        case .words(_, let digest):
            guard digest == content.wordsDigest else { throw ProjectSession.transcriptChanged }
            return self
        case .replace(let id, let asset):
            // Ids are used again after a removal.
            guard content.inputs.project.cutaways.contains(where: { $0.id == id && $0.asset == asset && $0.kind != .motion }) else {
                throw .user("The picture to replace was changed or removed meanwhile. Select it and try again.")
            }
            return self
        }
    }
}

extension ProjectSession {
    /// Puts a downloaded picture in its place: one version.
    @discardableResult
    public func placePicture(_ file: URL, _ place: PicturePlace, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        switch place {
        case .playhead(let time, _): try await addCutaway(file: file, at: time, expected: expected)
        case .words(let range, let digest): try await addCutaway(file: file, over: range, wordsDigest: digest, expected: expected)
        case .replace(let id, _): try await swapCutawayAsset(id: id, file: file, expected: expected)
        }
    }
}
