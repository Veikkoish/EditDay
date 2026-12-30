import EditDayCore
import EditDayGraphics
import EditDayMedia
import EditDayPipeline
import Foundation
import Observation

/// Overlays in the preview while they are changed. All are shown moved and turned at once. A text card is also drawn as one picture
/// with its new settings, until the full render is there, and the place of its text is measured.
@MainActor @Observable
final class TextCardModel {
    @ObservationIgnored weak var project: ProjectModel?
    /// The text of each card that was measured, in fractions of its page.
    private(set) var outlines: [String: NormalizedRect] = [:]
    /// Shared with the text editor, whose first picture then comes as quickly.
    @ObservationIgnored let still = MotionStill()

    private struct Draft {
        var params: JSONValue?
        var transform: OverlayTransform?
        /// Saved, but the preview still plays the edit from before.
        var isSaved = false
    }

    @ObservationIgnored private var drafts: [String: Draft] = [:]
    @ObservationIgnored private var pictures: [String: (spec: MotionSpec, picture: MotionStill.Picture)] = [:]
    @ObservationIgnored private var live: [String: LivePicture] = [:]
    /// Files the playing edit draws the cards from.
    @ObservationIgnored private var playing: [String: URL] = [:]
    @ObservationIgnored private var waiting: [String] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    func close() {
        task?.cancel()
        task = nil
        still.close()
    }

    /// Shows card `id` with `params` and at `transform`; nil = as saved. Call as often as the mouse moves: only the last one is drawn.
    func draft(_ id: String, params: JSONValue? = nil, transform: OverlayTransform? = nil) {
        drafts[id] = Draft(params: params, transform: transform)
        refresh(id)
    }

    /// After a drag. When it was saved, the draft stays until the preview plays the new edit.
    func endDraft(_ id: String, saved: Bool) {
        guard drafts[id] != nil else { return }
        if saved { drafts[id]?.isSaved = true } else { drafts[id] = nil }
        refresh(id)
    }

    func refresh(_ id: String) {
        if !waiting.contains(id) { waiting.append(id) }
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled, let self, !self.waiting.isEmpty { await self.update(self.waiting.removeFirst()) }
            self?.task = nil
        }
    }

    /// The project changed: every card that was looked at may look different.
    func contentChanged() {
        let ids = Set(cards.map(\.id)), all = Set(project?.content.inputs.project.cutaways.map(\.id) ?? [])
        for id in Set(pictures.keys).subtracting(ids).union(Set(live.keys).union(drafts.keys).subtracting(all)) {
            (pictures[id], live[id], outlines[id], drafts[id]) = (nil, nil, nil, nil)
        }
        var shown = Set(pictures.keys)
        if case .graphic(let id) = project?.timeline.selected, ids.contains(id) { shown.insert(id) }
        shown.forEach(refresh)
        cards.filter { $0.animateIn?.kind == .type }.forEach(renderTyping)
    }

    /// Trimming a typed text changes when its letters come, so its movie is made again.
    private func renderTyping(_ card: Cutaway) {
        guard let project else { return }
        let inputs = project.content.inputs, dir = project.directory
        Task { [weak project] in
            let draft = await Task.detached { try? TextCardPreview.draft(cutaway: card, inputs: inputs, projectDir: dir) }.value
            guard let project, draft?.isRendered == false, !project.timeline.rendering.contains(card.id),
                  project.content.inputs.project.cutaways.contains(card) else { return }
            project.timeline.render(id: card.id)
        }
    }

    /// The preview plays the current edit now.
    func previewReplaced() {
        playing = project?.content.inputs.cutawayAssets ?? [:]
        for (id, draft) in drafts where draft.isSaved { drafts[id] = nil }
        Set(live.keys).union(pictures.keys).forEach(refresh)
    }

    /// For snapshots, which do not wait for tasks.
    func measure(_ id: String) async { await update(id) }

    private var cards: [Cutaway] { project?.content.inputs.project.cutaways.filter(TextCard.isCard) ?? [] }

    private func update(_ id: String) async {
        guard let project else { return }
        guard let card = cards.first(where: { $0.id == id }) else {
            // Everything else is only moved and turned.
            let wanted = drafts[id]?.transform.map { LivePicture(transform: $0) }
            guard wanted != nil || live[id] != nil else { return }
            live[id] = wanted
            return project.playback.show(live: live)
        }
        let draft = drafts[id], inputs = project.content.inputs, dir = project.directory
        // A saved draft is the project's own by now, unless it is still being read.
        let params = draft?.params
        guard let wanted = await Task.detached(operation: { try? TextCardPreview.draft(cutaway: card, params: params, inputs: inputs, projectDir: dir) }).value
        else { return }
        if pictures[id]?.spec != wanted.spec {
            guard let picture = try? await still.draw(wanted.spec), !Task.isCancelled else { return }
            pictures[id] = (wanted.spec, picture)
            if outlines[id] != picture.text { outlines[id] = picture.text }
        }
        let isPlaying = wanted.isRendered && playing[id]?.lastPathComponent == URL(fileURLWithPath: wanted.asset).lastPathComponent
        let now = drafts[id]
        let show = isPlaying && now?.params == nil ? nil : pictures[id]?.picture.image
        guard show != nil || now?.transform != nil || live[id] != nil else { return }
        live[id] = show == nil && now?.transform == nil ? nil : LivePicture(image: show, transform: now?.transform)
        project.playback.show(live: live)
    }
}
