import EditDayCore
import EditDayPipeline
import SwiftUI

/// Switching rows (a click on their name) and single items (H over them) off and on.
extension TimelineModel {
    /// The rows of the timeline from top to bottom.
    enum Row: Equatable { case captions, overlays(Int), picture, cameraSound, audio(Int) }

    var rows: [Row] {
        [.captions] + cutawayLanes.map { .overlays($0) } + [.picture, .cameraSound] + audioRows.indices.map { .audio($0) }
    }

    // MARK: - Rows

    func isOff(_ row: Row) -> Bool {
        switch row {
        case .captions: trackState.captionsHidden
        case .overlays(let lane): trackState.hidden.contains(lane)
        case .picture: trackState.pictureHidden
        case .cameraSound: project?.content.inputs.project.audioMix?.camera.muted == true
        case .audio(let row): audioRows.indices.contains(row) && audioRows[row].allSatisfy(\.level.muted)
        }
    }

    func toggle(_ row: Row) {
        switch row {
        case .captions: trackState.captionsHidden.toggle(); trackStateChanged()
        case .overlays(let lane): toggleTrackHidden(lane)
        case .picture: trackState.pictureHidden.toggle(); trackStateChanged()
        case .cameraSound, .audio: toggleSound(row)
        }
    }

    /// Sound rows are part of the mix, so muting one is an edit that can be undone.
    private func toggleSound(_ row: Row) {
        guard let project, !committing else { return }
        let base = project.base, off = !isOff(row)
        var mix = project.content.inputs.project.audioMix ?? ProjectAudio()
        if case .audio(let index) = row {
            for track in audioRows[index] { mix = mix.updatingTrack(track.id, muted: off) }
        } else { mix.camera.muted = off }
        let value = mix
        commit { session throws(PipelineError) in try await session.setAudioMix(value, expected: base) }
    }

    private func trackStateChanged() {
        saveTrackState()
        Task { await project?.session.reloadContent() }
    }

    // MARK: - The item under the pointer

    /// H: hides or shows (sound: mutes or plays) what the pointer is over.
    func toggleItemUnderPointer() {
        guard let project, !committing, drag == nil else { return }
        guard let point = pointer, let (row, time) = place(at: point) else {
            project.statusLine = "Point at a clip on the timeline to hide or show it."
            return
        }
        let content = project.content
        switch row {
        case .captions:
            if let shown = content.captions.first(where: { $0.outputStart <= time && time < $0.outputEnd }) {
                hide(shown)
            } else if let hidden = content.hiddenCaptions.first(where: { $0.outputStart <= time && time < $0.outputEnd }) {
                project.showCaption(hidden)
            }
        case .overlays(let lane):
            guard !trackState.locked.contains(lane) else { project.statusLine = "The track is locked."; return }
            // The later one is drawn on top.
            guard let block = blocks.last(where: { self.lane($0.id) == lane && $0.range.contains(time) }) else { return }
            toggle(.graphic(block.id), name: block.cutaway.title)
        case .picture, .cameraSound:
            guard let clip = content.map.entries.first(where: { $0.outputStart <= time && time < $0.outputEnd }) else { return }
            if row == .picture { toggle(.picture(clip.cutID), name: "a clip's picture") } else { toggle(.cameraSound(clip.cutID), name: "a clip's sound") }
        case .audio(let index):
            let entries = content.map.entries
            guard let track = audioRows[index].last(where: { track in
                let length = track.sourceDuration ?? audioDurations[track.id] ?? 0
                return WaveformSpan.spans(of: track, duration: length, entries: entries).contains { $0.range.contains(time) }
            }) else { return }
            toggle(.audio(track.id), name: track.name)
        }
    }

    private func hide(_ shown: CaptionItem) {
        guard let project else { return }
        let caption = project.content.timeline.captions[shown.id]
        if caption.isManual { setOff([.manualCaption(caption.id)], off: true, name: "a caption") } else {
            project.setCaption(project.captionTarget(shown), text: "")
        }
    }

    // MARK: - The selected item

    func isOff(_ target: PrecisionTarget) -> Bool {
        guard let project = project?.content.inputs.project else { return false }
        return switch target {
        case .picture(let id): ItemVisibility.isOff(.picture(id), in: project) ?? false
        case .graphic(let id): ItemVisibility.isOff(.graphic(id), in: project) ?? false
        case .audio(let id): ItemVisibility.isOff(.audio(id), in: project) ?? false
        // A hidden caption is not on the timeline, so it cannot be selected.
        case .caption: false
        }
    }

    /// The same as H over the item.
    func toggleOff(_ target: PrecisionTarget) {
        guard let project, !committing, !isLocked(target) else { return }
        let content = project.content
        switch target {
        case .picture(let id): toggle(.picture(id), name: "a clip's picture")
        case .graphic(let id): toggle(.graphic(id), name: content.inputs.project.cutaways.first { $0.id == id }?.title ?? id)
        case .audio(let id): toggle(.audio(id), name: content.inputs.project.audioMix?.tracks.first { $0.id == id }?.name ?? "a sound")
        case .caption(let id):
            guard let i = content.timeline.captions.firstIndex(where: { $0.id == id }), content.captions.indices.contains(i) else { return }
            hide(content.captions[i])
        }
    }

    /// Mutes or plays the camera sound of one clip.
    func toggleSound(ofClip id: String) { toggle(.cameraSound(id), name: "a clip's sound") }

    private func toggle(_ item: ItemVisibility.Item, name: String) {
        guard let project, let off = ItemVisibility.isOff(item, in: project.content.inputs.project) else { return }
        setOff([item], off: !off, name: name)
    }

    func setOff(_ items: [ItemVisibility.Item], off: Bool, name: String) {
        guard let base = project?.base else { return }
        commit { session throws(PipelineError) in try await session.setOff(items, off: off, name: name, expected: base) }
    }

    /// The row and time at a point of the lane stack; nil on the ruler, between rows and below them.
    private func place(at point: CGPoint) -> (Row, Double)? {
        let y = point.y - Self.marqueeTop
        guard y >= 0, point.x >= 0 else { return nil }
        let index = Int(y / rowStride), rows = rows
        guard rows.indices.contains(index), y - Double(index) * rowStride <= rowStride - Self.rowGap else { return nil }
        return (rows[index], currentViewport.time(at: point.x))
    }
}
