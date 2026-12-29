import EditDayCore
import Foundation

extension ProjectSession {
    /// Copies clips from this session without changing the project: overlays, clips of V1 and free sound. Captions, and sound that is linked
    /// to a camera, follow the footage and cannot be copied.
    public func copy(_ targets: Set<PrecisionTarget>) throws(PipelineError) -> TimelineClipboard {
        guard !targets.isEmpty else { throw .user("Select at least one clip.") }
        var graphics = Set<String>(), pictures = Set<String>(), sounds = Set<UUID>()
        for target in targets {
            switch target {
            case .graphic(let id): graphics.insert(id)
            case .picture(let id): pictures.insert(id)
            case .audio(let id): sounds.insert(id)
            case .caption: throw .user("Captions cannot be copied.")
            }
        }
        let items = content.editing.cutaways.filter { graphics.contains($0.id) }.sorted {
            if $0.outputStart != $1.outputStart { return $0.outputStart < $1.outputStart }
            if $0.lane != $1.lane { return $0.lane < $1.lane }
            return $0.id < $1.id
        }
        let entries = content.map.entries.filter { pictures.contains($0.cutID) }.sorted { $0.outputStart < $1.outputStart }
        let tracks = (snapshot.project.audioMix?.tracks ?? []).filter { sounds.contains($0.id) && $0.referenceSource == nil }
        guard items.count == graphics.count, entries.count == pictures.count, tracks.count == sounds.count else {
            throw .user("A clip is no longer available.")
        }
        func start(_ track: ProjectAudioTrack) -> Double { max(0, track.offset + (track.trimIn ?? 0)) }
        let cuts = TimelineBuilder.effectiveCuts(snapshot.project)
        let clips = entries.compactMap { entry in cuts.first { $0.id == entry.cutID } }
        let closed = TimelineMap(cuts: clips.map { var clip = $0; clip.outputStart = nil; return clip }).entries
        guard closed.count == entries.count else { throw .user("A clip is no longer available.") }
        let origin = (items.map(\.outputStart) + tracks.map(start)).min() ?? 0
        /// From where the paste begins. With clips of V1 that is the first of them, and everything else keeps its place over the clip it
        /// starts on, also when the gaps between them close. It can lie before the first.
        func offset(_ time: Double) -> Double {
            guard !entries.isEmpty else { return time - origin }
            let i = entries.lastIndex { $0.outputStart <= time + 1e-6 } ?? 0
            return closed[i].outputStart + time - entries[i].outputStart
        }
        let originals = Dictionary(snapshot.project.cutaways.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let lane = items.first?.lane ?? 0
        let overlays = try items.map { item throws(PipelineError) -> TimelineClipboard.Overlay in
            guard let cutaway = originals[item.id], ["photo", "video", "motion"].contains(item.kind),
                  item.outputEnd > item.outputStart else { throw .user("Unsupported overlay.") }
            return TimelineClipboard.Overlay(cutaway: cutaway, originalStart: item.outputStart,
                                             range: offset(item.outputStart)...(offset(item.outputStart) + item.duration), laneOffset: item.lane - lane)
        }
        return TimelineClipboard(originProjectID: snapshot.project.id, anchorLane: lane, overlays: overlays, pictures: clips.isEmpty ? nil : clips,
                                 sounds: tracks.isEmpty ? nil : tracks.map { track in
                                     var heard = track
                                     // What lies before the start of the timeline is not heard, and not copied.
                                     if track.offset + (track.trimIn ?? 0) < 0 { heard.trimIn = -track.offset }
                                     return .init(track: heard, start: offset(start(track)))
                                 })
    }

    /// Paste as one strict edit, or not at all. Clips of V1 are inserted, and what comes later makes room. Overlays go on the track they came
    /// from, or the nearest one with room; on `lane` and nowhere else when it is given.
    @discardableResult
    public func paste(_ clipboard: TimelineClipboard, at time: Double, lane: Int? = nil,
                      expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        let dir = directory
        let tracks = try await io.run { () throws(PipelineError) in EditorTrackState.load(directory: dir) }
        return try await edit(command: "timeline-paste", expected: expected) { project, content throws(PipelineError) in
            guard clipboard.originProjectID == project.id, clipboard.count > 0,
                  time.isFinite, time >= 0, content.duration.isFinite else {
                throw .user("Clipboard does not belong to this project or has an invalid position.")
            }
            var room = PasteRoom(map: content.map, end: content.duration, time: time,
                                 occupied: content.editing.cutaways.map { ($0.lane, $0.outputStart, $0.outputEnd) })
            if let pictures = clipboard.pictures, !pictures.isEmpty {
                do { room.makeRoom(try PrecisionPicture.insert(pictures, into: &project, at: time)) } catch { throw .user(error.localizedDescription) }
                room.map = TimelineMap(cuts: TimelineBuilder.effectiveCuts(project))
            }
            if !clipboard.overlays.isEmpty { try room.paste(clipboard, lane: lane, tracks: tracks, into: &project) }
            if let sounds = clipboard.sounds, !sounds.isEmpty {
                var mix = project.audioMix ?? ProjectAudio()
                for sound in sounds {
                    guard sound.start.isFinite else { throw .user("Invalid copied sound.") }
                    guard room.time + sound.start >= -1e-9 else { throw .user(PasteRoom.early) }
                    var track = sound.track.copy(id: UUID())
                    track.offset = room.time + sound.start - (track.trimIn ?? 0)
                    // No longer beside the clip it was taken from.
                    track.origin = nil
                    mix.tracks.append(track)
                }
                project.audioMix = mix
            }
            return "Pasted \(counted(clipboard.count, "clip"))"
        }
    }
}

/// Where pasted overlays can go.
private struct PasteRoom {
    var map: TimelineMap
    var end: Double
    var time: Double
    var occupied: [(lane: Int, start: Double, end: Double)]
    static let early = "What was copied starts before the first clip and would begin before the video does. Move the playhead later."

    /// After clips were inserted on V1: everything later moved.
    mutating func makeRoom(_ inserted: Range<Double>) {
        let at = inserted.lowerBound, length = inserted.upperBound - at
        occupied = occupied.map { ($0.lane, $0.start < at - 1e-9 ? $0.start : $0.start + length, $0.end <= at + 1e-9 ? $0.end : $0.end + length) }
        (time, end) = (at, end + length)
    }

    func paste(_ clipboard: TimelineClipboard, lane: Int?, tracks: EditorTrackState, into project: inout Project) throws(PipelineError) {
        let existing = project.cutaways.map { max(0, -$0.lane) }.max() ?? 0
        let limits = (-min(Cutaway.maxVideoTracks, max(tracks.addedVideoTracks, existing)))...1
        for item in clipboard.overlays {
            guard item.laneOffset >= -Cutaway.maxVideoTracks - 1, item.laneOffset <= Cutaway.maxVideoTracks + 1,
                  item.range.lowerBound.isFinite, item.range.upperBound.isFinite, item.originalStart.isFinite,
                  item.range.upperBound > item.range.lowerBound, ["photo", "video", "motion"].contains(item.cutaway.kind.rawValue) else {
                throw .user("Invalid clipboard overlay.")
            }
            guard time + item.range.lowerBound >= -1e-9 else { throw .user(Self.early) }
            guard time + item.range.upperBound <= end + 1e-9 else {
                throw .user("There is not enough room before the end of the video. Move the playhead earlier.")
            }
        }
        for (i, a) in clipboard.overlays.enumerated() {
            guard !clipboard.overlays.dropFirst(i + 1).contains(where: { b in
                a.laneOffset == b.laneOffset && a.range.lowerBound < b.range.upperBound - 1e-9 && b.range.lowerBound < a.range.upperBound - 1e-9
            }) else { throw .user("Without the gaps between the copied clips, their graphics would lie over each other. Copy them in parts.") }
        }
        func isFree(_ anchor: Int) -> Bool {
            clipboard.overlays.allSatisfy { item in
                let lane = anchor + item.laneOffset, from = time + item.range.lowerBound, to = time + item.range.upperBound
                return limits.contains(lane) && !tracks.locked.contains(lane)
                    && !occupied.contains { $0.lane == lane && from < $0.end - 1e-9 && to > $0.start + 1e-9 }
            }
        }
        let wanted = lane ?? clipboard.anchorLane
        // Graphics stay on the graphics tracks and video on the video tracks, whose clips lie under them.
        let others = lane != nil ? [] : limits.filter { ($0 < 0) == (wanted < 0) && $0 != wanted }.sorted { abs($0 - wanted) < abs($1 - wanted) }
        guard let anchor = ([wanted] + others).first(where: isFree) else {
            throw .user("There is no free track here. Move the playhead, or make room.")
        }
        var additions: [Cutaway] = []
        for item in clipboard.overlays {
            let start = time + item.range.lowerBound, end = time + item.range.upperBound
            var piece = item.cutaway
            piece.id = CutawayEdit.nextID(project.cutaways + additions)
            piece.lane = anchor + item.laneOffset
            // The place on the timeline counts; the anchors only follow where there is footage below, not in a gap.
            if let first = map.sourceTime(forOutput: start), let last = map.sourceTime(forOutput: end) {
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
        }
        project.cutaways += additions
    }
}
