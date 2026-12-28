import EditDayCore
import EditDayPipeline
import SwiftUI

/// Marks on a V1 clip. They are made by asking the agent for them; here they can be changed a little or removed.
struct ClipHighlights: View {
    let model: ProjectModel
    let cutID: String
    let marks: [PictureHighlight]
    var still = false
    var now: Double?
    @State private var draft: PictureEditor.MarksDraft?
    @State private var selected: String?

    init(model: ProjectModel, cutID: String, marks: [PictureHighlight], still: Bool = false, now: Double? = nil) {
        self.model = model; self.cutID = cutID; self.marks = marks; self.still = still; self.now = now
        _selected = State(initialValue: still ? marks.first?.id : nil)
    }

    private var target: String { "V1:" + cutID }

    private var clock: MarkClock {
        guard let entry = model.content.map.entries.first(where: { $0.cutID == cutID }) else { return MarkClock(localTime: nil) { $0 } }
        let time = now ?? model.playback.time
        return MarkClock(localTime: time >= entry.outputStart && time < entry.outputEnd ? entry.cutTime(atOutput: time) : nil) {
            entry.outputStart + ($0 - entry.sourceIn) / entry.speed
        }
    }

    var body: some View {
        HighlightList(clock: clock, marks: draft?.marks ?? marks, selected: $selected, still: still, add: nil, change: edit, commit: finish,
                      delete: { id in save(marks.filter { $0.id != id }, base: model.base) },
                      setColor: { id, color in
                          guard let i = marks.firstIndex(where: { $0.id == id }), marks[i].color != color else { return }
                          var changed = marks
                          changed[i].color = color
                          save(changed, base: model.base)
                      })
            .disabled(model.timeline.committing || model.timeline.isLocked(.picture(cutID)))
            // The draft stays until the edit has landed, so nothing jumps back in between.
            .onChange(of: model.timeline.committing) { _, committing in if !committing { draft = nil } }
            .onChange(of: model.base) { draft = nil }
            .onChange(of: selected) { _, id in model.timeline.openMark = id.map { EditorUIState.Mark(clip: target, id: $0) } }
            .onDisappear { if model.timeline.openMark?.clip == target { model.timeline.openMark = nil } }
    }

    /// Changes one mark's draft, always from how it was when the gesture began.
    private func edit(_ id: String, _ change: (PictureHighlight) -> PictureHighlight) {
        if draft == nil {
            model.playback.pause()
            draft = PictureEditor.MarksDraft(base: model.base, origin: marks, marks: marks)
        }
        guard let origin = draft?.origin, let index = origin.firstIndex(where: { $0.id == id }) else { return }
        draft?.marks[index] = change(origin[index])
    }

    private func finish() {
        guard let done = draft else { return }
        guard done.marks != done.origin else { draft = nil; return }
        save(done.marks, base: done.base)
    }

    private func save(_ marks: [PictureHighlight], base: EditBase) { model.saveHighlights(marks, id: target, base: base) }
}
