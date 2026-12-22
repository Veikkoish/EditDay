import EditDayCore
import Foundation

extension ProjectSession {
    /// Copies rendered overlay ranges from this session without changing the project.
    public func copyOverlays(ids: Set<String>) throws(PipelineError) -> TimelineClipboard {
        guard !ids.isEmpty else { throw .user("Select at least one overlay.") }
        let items = content.timeline.cutaways.filter { ids.contains($0.id) }.sorted {
            if $0.outputStart != $1.outputStart { return $0.outputStart < $1.outputStart }
            if $0.lane != $1.lane { return $0.lane < $1.lane }
            return $0.id < $1.id
        }
        guard items.count == ids.count, let first = items.first else { throw .user("An overlay is no longer available.") }
        let originals = Dictionary(snapshot.project.cutaways.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let overlays = try items.map { item throws(PipelineError) -> TimelineClipboard.Overlay in
            guard let cutaway = originals[item.id], ["photo", "video", "motion"].contains(item.kind),
                  item.outputEnd > item.outputStart else { throw .user("Unsupported overlay.") }
            return TimelineClipboard.Overlay(cutaway: cutaway, originalStart: item.outputStart,
                                             range: (item.outputStart - first.outputStart)...(item.outputEnd - first.outputStart),
                                             laneOffset: item.lane - first.lane)
        }
        return TimelineClipboard(originProjectID: snapshot.project.id, anchorLane: first.lane, overlays: overlays)
    }

    /// Paste as one strict edit. A collision, locked lane, or out-of-bounds group rejects the entire paste.
    @discardableResult
    public func pasteOverlays(_ clipboard: TimelineClipboard, at time: Double, lane: Int? = nil,
                              expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        let dir = directory
        let tracks = try await io.run { () throws(PipelineError) in EditorTrackState.load(directory: dir) }
        return try await edit(command: "overlay-paste", expected: expected) { project, content throws(PipelineError) in
            guard clipboard.originProjectID == project.id, !clipboard.overlays.isEmpty,
                  time.isFinite, time >= 0, content.duration.isFinite else {
                throw .user("Clipboard does not belong to this project or has an invalid position.")
            }
            let anchor = lane ?? clipboard.anchorLane
            let existing = project.cutaways.map { max(0, -$0.lane) }.max() ?? 0
            let limits = (-min(Cutaway.maxVideoTracks, max(tracks.addedVideoTracks, existing)))...1
            guard limits.contains(anchor) else { throw .user("Invalid destination lane.") }
            var occupied = content.timeline.cutaways.map { ($0.lane, $0.outputStart, $0.outputEnd) }
            var additions: [Cutaway] = []
            for item in clipboard.overlays {
                guard item.laneOffset >= -Cutaway.maxVideoTracks - 1, item.laneOffset <= Cutaway.maxVideoTracks + 1,
                      item.range.lowerBound.isFinite, item.range.upperBound.isFinite,
                      item.originalStart.isFinite, item.range.lowerBound >= 0,
                      item.range.upperBound > item.range.lowerBound,
                      ["photo", "video", "motion"].contains(item.cutaway.kind.rawValue) else {
                    throw .user("Invalid clipboard overlay.")
                }
                let destination = anchor + item.laneOffset
                let start = time + item.range.lowerBound, end = time + item.range.upperBound
                guard limits.contains(destination), !tracks.locked.contains(destination),
                      end.isFinite, end <= content.duration + 1e-9 else {
                    throw .user("Paste exceeds the timeline or targets a locked lane.")
                }
                guard !occupied.contains(where: {
                    $0.0 == destination && start < $0.2 - 1e-9 && end > $0.1 + 1e-9
                }) else { throw .user("Another overlay occupies the destination.") }
                var piece = item.cutaway
                piece.id = CutawayEdit.nextID(project.cutaways + additions)
                piece.lane = destination
                // The place on the timeline counts; the anchors only follow where there is footage below, not in a gap.
                if let first = content.map.sourceTime(forOutput: start), let last = content.map.sourceTime(forOutput: end) {
                    piece.start = .t(first.time)
                    piece.end = .t(last.time)
                }
                piece.manualRange = start...end
                if let original = piece.motionRange {
                    let delta = start - item.originalStart
                    let lo = original.lowerBound + delta, hi = original.upperBound + delta
                    guard lo.isFinite, hi.isFinite, lo <= hi else { throw .user("Invalid animation range.") }
                    piece.motionRange = lo...hi
                } else if piece.kind.rawValue == "motion" || piece.motion != nil {
                    piece.motionRange = start...end
                }
                additions.append(piece)
                occupied.append((destination, start, end))
            }
            project.cutaways += additions
            return "Pasted \(counted(additions.count, "overlay"))"
        }
    }
}
