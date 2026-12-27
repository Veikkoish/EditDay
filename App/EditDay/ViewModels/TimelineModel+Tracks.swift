import EditDayCore
import EditDayPipeline
import Foundation

/// A deleted overlay track: which clips and settings were there before and after.
struct TrackDeletion {
    let cutawaysBefore: [Cutaway], cutawaysAfter: [Cutaway]
    let stateBefore: EditorTrackState, stateAfter: EditorTrackState
}

/// Whole tracks: deleting them, and which row each audio clip sits on.
extension TimelineModel {
    // MARK: - Audio rows

    /// Tracks with the durations their lanes loaded, for projects that never stored them.
    private var audioTracks: [ProjectAudioTrack] {
        (project?.content.inputs.project.audioMix?.tracks ?? []).map { track in
            var known = track
            if known.sourceDuration == nil { known.sourceDuration = audioDurations[track.id] }
            return known
        }
    }

    /// A2, A3, … from top to bottom.
    var audioRows: [[ProjectAudioTrack]] {
        guard let project else { return [] }
        let tracks = audioTracks
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return AudioLanes.rows(tracks, map: project.content.map).map { $0.compactMap { byID[$0] } }
    }

    func audioRow(of id: UUID) -> Int? { audioRows.firstIndex { $0.contains { $0.id == id } } }

    func moveAudio(_ id: UUID, toRow row: Int) {
        guard let base = project?.base, let track = audioTracks.first(where: { $0.id == id }) else { return }
        placeAudio(track, row: row, base: base)
    }

    func placeAudio(_ edited: ProjectAudioTrack, row: Int, base: EditBase) {
        guard let project, var mix = project.content.inputs.project.audioMix else { return }
        let id = edited.id
        mix.tracks = AudioLanes.place(edited, row: row, in: audioTracks, map: project.content.map)
        guard mix != project.content.inputs.project.audioMix else { return }
        let value = mix, wanted = row
        commit(after: { [weak self] in
            guard let self, let landed = audioRow(of: id), landed != wanted, wanted < audioRows.count else { return }
            self.project?.statusLine = "A\(wanted + 2) already has sound at that time, so the clip is on A\(landed + 2)."
        }) { session throws(PipelineError) in try await session.setAudioMix(value, expected: base) }
    }

    /// One edit of the mix; nothing happens when `change` changes nothing.
    func changeMix(base: EditBase, _ change: (inout ProjectAudio) -> Void) {
        guard let project else { return }
        let old = project.content.inputs.project.audioMix ?? ProjectAudio()
        var mix = old
        change(&mix)
        guard mix != old else { return }
        let value = mix
        commit { session throws(PipelineError) in try await session.setAudioMix(value, expected: base) }
    }

    func deleteAudioRow(_ row: Int) {
        let rows = audioRows
        guard rows.indices.contains(row), let base = project?.base,
              var mix = project?.content.inputs.project.audioMix else { return }
        let gone = Set(rows[row].map(\.id))
        mix.tracks.removeAll { gone.contains($0.id) }
        let value = mix
        project?.playback.pause()
        commit(after: { [weak self] in self?.project?.statusLine = "Deleted A\(row + 2). ⌘Z brings it back." }) {
            session throws(PipelineError) in try await session.setAudioMix(value, expected: base)
        }
    }

    // MARK: - Video and graphics tracks

    /// A graphics row is hidden only while deleted and empty.
    func showsGraphics(_ lane: Int) -> Bool {
        !trackState.closedGraphics.contains(lane)
            || project?.content.inputs.project.cutaways.contains { $0.lane == lane } == true
    }

    func showGraphicsTracks() {
        trackState.closedGraphics = []
        saveTrackState()
    }

    /// Deletes a track and its clips as one edit; video tracks above it move down one.
    func deleteTrack(_ lane: Int) {
        guard let project, !committing, !trackState.locked.contains(lane) else { return }
        let before = project.content.inputs.project
        var edited = before
        OverlayTracks.delete(lane: lane, project: &edited)
        var state = trackState
        state.removeTrack(lane)
        guard edited.cutaways != before.cutaways else {
            trackState = state
            saveTrackState()
            reloadForTracks()
            return
        }
        let deletion = TrackDeletion(cutawaysBefore: before.cutaways, cutawaysAfter: edited.cutaways,
                                     stateBefore: trackState, stateAfter: state)
        let base = project.base, name = Self.laneName(lane)
        project.playback.pause()
        trackDeletions.append(deletion)
        commit(after: { [weak self] in self?.project?.statusLine = "Deleted \(name). ⌘Z brings it back." }) {
            session throws(PipelineError) in try await session.deleteTrack(lane: lane, expected: base)
        }
    }

    /// Track settings live outside the project history, so they follow the clips when a deletion lands, is undone
    /// or is redone.
    func followTrackHistory(_ cutaways: [Cutaway]) {
        for deletion in trackDeletions.reversed() {
            if cutaways == deletion.cutawaysAfter, trackState == deletion.stateBefore {
                trackState = deletion.stateAfter
            } else if cutaways == deletion.cutawaysBefore, trackState == deletion.stateAfter {
                trackState = deletion.stateBefore
            } else { continue }
            saveTrackState()
            reloadForTracks()
            return
        }
    }

    private func reloadForTracks() {
        Task { await project?.session.reloadContent() }
    }
}
