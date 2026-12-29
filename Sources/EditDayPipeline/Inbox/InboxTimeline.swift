import EditDayCore
import Foundation

/// Lays the videos of a project made on the phone one after the other, so that `eday transcribe` and `eday roughcut` can start at once.
enum InboxTimeline {
    /// Puts `new` among the clips that were laid out before it. False, and nothing changed, once anybody has edited: then new footage only
    /// goes to the sources, as with every other import.
    static func place(_ new: InboxState.Clip, among before: [InboxState.Clip], in project: inout Project) throws -> Bool {
        guard project.transcript == nil, project.cutaways.isEmpty, let source = project.sources.first(where: { $0.mediaId == new.mediaId }),
              !project.cuts.contains(where: { $0.source == source.id }) else { return false }
        let laid = before.enumerated().sorted { ($0.element.place, $0.offset) < ($1.element.place, $1.offset) }.map(\.element)
        guard laid.count == project.cuts.count else { return false }
        var at = 0.0
        for (clip, cut) in zip(laid, project.cuts) {
            guard let own = project.sources.first(where: { $0.id == cut.source }), own.mediaId == clip.mediaId,
                  cut == Cut(id: cut.id, source: cut.source, in: 0, out: cut.out),
                  own.duration - cut.out < 1.01 / project.format.fps else { return false }
            if clip.place <= new.place { at += cut.out }
        }
        try PrecisionPicture.insert(source, into: &project, at: at)
        project.timelineCleared = nil
        return true
    }
}
