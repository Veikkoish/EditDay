import AppKit
import EditDayCore
import EditDayPipeline

private struct TimelinePasteboard: Codable {
    var directory: String
    var clipboard: TimelineClipboard
}

/// ⌘C, ⌘X and ⌘V for the clips on the timeline.
extension TimelineModel {
    private static let clipboardType = NSPasteboard.PasteboardType("com.fridaybuilds.editday.timeline.v1")
    private static let largest = 8 << 20

    /// What of the selection can be copied. Captions and linked microphones follow the footage.
    private var copyable: Set<PrecisionTarget> {
        let tracks = project?.content.inputs.project.audioMix?.tracks ?? []
        return selection.targets.filter { target in
            switch target {
            case .graphic, .picture: true
            case .audio(let id): tracks.contains { $0.id == id && $0.referenceSource == nil }
            case .caption: false
            }
        }
    }
    var canCopy: Bool { !copyable.isEmpty }
    var canPaste: Bool { pasteboardContent != nil && !committing }

    private var pasteboardContent: TimelineClipboard? {
        guard let project, let data = NSPasteboard.general.data(forType: Self.clipboardType), data.count <= Self.largest,
              let stored = try? JSONDecoder().decode(TimelinePasteboard.self, from: data),
              stored.directory == project.directory.standardizedFileURL.resolvingSymlinksInPath().path else { return nil }
        return stored.clipboard
    }

    func copySelection() {
        let targets = copyable
        Task { if await copy(targets) { project?.statusLine = "Copied \(counted(targets.count, "clip"))" } }
    }

    /// Copies, and deletes only once that worked: one undo step.
    func cutSelection() {
        let targets = copyable
        guard !targets.isEmpty, !committing, drag == nil else { return }
        guard !targets.contains(where: isLocked) else {
            project?.statusLine = "Unlock the track before editing its clips."
            return
        }
        Task {
            guard await copy(targets) else { return }
            delete(targets)
        }
    }

    private func copy(_ targets: Set<PrecisionTarget>) async -> Bool {
        guard let project, !targets.isEmpty else { return false }
        do {
            let content = try await project.session.copy(targets)
            let data = try JSONEncoder().encode(TimelinePasteboard(
                directory: project.directory.standardizedFileURL.resolvingSymlinksInPath().path, clipboard: content))
            guard data.count <= Self.largest else {
                project.errorMessage = "These clips are too much for the clipboard. Copy fewer at a time."
                return false
            }
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setData(data, forType: Self.clipboardType)
        } catch {
            project.errorMessage = error.localizedDescription
            return false
        }
    }

    /// At the playhead. The pasted clips become the selection.
    func paste(lane: Int? = nil) {
        guard let project, !committing, let clipboard = pasteboardContent else { return }
        project.playback.pause()
        let base = project.base, time = project.playback.time
        let known = Set(project.content.inputs.project.cutaways.map(\.id)), cuts = Set(project.content.map.entries.map(\.cutID))
        let sounds = Set((project.content.inputs.project.audioMix?.tracks ?? []).map(\.id))
        commit(after: { [weak self, weak project] in
            guard let self, let project else { return }
            selection.clear()
            let now = project.content.inputs.project
            // A clip divided at the playhead has a new second half too, after the pasted ones.
            for entry in project.content.map.entries.filter({ !cuts.contains($0.cutID) }).prefix(clipboard.pictures?.count ?? 0) {
                selection.toggle(.picture(entry.cutID))
            }
            for track in now.audioMix?.tracks ?? [] where !sounds.contains(track.id) { selection.toggle(.audio(track.id)) }
            for clip in now.cutaways where !known.contains(clip.id) {
                selection.toggle(.graphic(clip.id))
                if clip.kind == .motion { render(id: clip.id) }
            }
        }) { session throws(PipelineError) in
            try await session.paste(clipboard, at: time, lane: lane, expected: base)
        }
    }
}
