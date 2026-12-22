import AppKit
import EditDayCore
import EditDayPipeline

private struct OverlayPasteboard: Codable {
    var directory: String
    var clipboard: TimelineClipboard
}

extension TimelineModel {
    private static let clipboardType = NSPasteboard.PasteboardType("com.fridaybuilds.editday.overlays.v1")
    var canCopyOverlays: Bool {
        !selection.isEmpty && selection.targets.allSatisfy { if case .graphic = $0 { true } else { false } }
    }
    var canPasteOverlays: Bool { pasteboardContent != nil && !committing }

    private var pasteboardContent: TimelineClipboard? {
        guard let project, let data = NSPasteboard.general.data(forType: Self.clipboardType), data.count <= 1_048_576,
              let stored = try? JSONDecoder().decode(OverlayPasteboard.self, from: data),
              stored.directory == project.directory.standardizedFileURL.resolvingSymlinksInPath().path else { return nil }
        return stored.clipboard
    }

    func copyOverlays() {
        guard let project, canCopyOverlays else { return }
        let ids = Set(selection.targets.compactMap { target -> String? in if case .graphic(let id) = target { id } else { nil } })
        Task {
            do {
                let content = try await project.session.copyOverlays(ids: ids)
                let envelope = OverlayPasteboard(directory: project.directory.standardizedFileURL.resolvingSymlinksInPath().path, clipboard: content)
                let data = try JSONEncoder().encode(envelope)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setData(data, forType: Self.clipboardType)
                project.statusLine = "Copied \(counted(ids.count, "overlay"))"
            } catch { project.errorMessage = error.localizedDescription }
        }
    }

    func pasteOverlays(lane destination: Int? = nil) {
        guard let project, !committing, let clipboard = pasteboardContent else { return }
        let lane = destination ?? selected.flatMap { target -> Int? in
            if case .graphic(let id) = target { self.lane(id) } else { nil }
        }
        let base = project.base, time = project.playback.time
        let before = Set(project.content.inputs.project.cutaways.map(\.id))
        commit(after: { [weak self, weak project] in
            guard let self, let project else { return }
            let added = project.content.inputs.project.cutaways.filter { !before.contains($0.id) }
            self.selection.clear()
            for clip in added {
                self.selection.toggle(.graphic(clip.id))
                if clip.kind == .motion { self.render(id: clip.id) }
            }
        }) { session throws(PipelineError) in
            try await session.pasteOverlays(clipboard, at: time, lane: lane, expected: base)
        }
    }
}
