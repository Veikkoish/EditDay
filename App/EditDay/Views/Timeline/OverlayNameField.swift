import EditDayCore
import EditDayPipeline
import SwiftUI

/// The overlay's name, edited in place. Return or leaving the field saves it.
struct OverlayNameField: View {
    let model: ProjectModel
    let cutaway: Cutaway
    var still: Bool
    @State private var draft = ""
    /// State the edit started on (focus gained).
    @State private var base: EditBase?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: CutawayBlockView.icon(cutaway.kind.rawValue))
            if still {
                Text(cutaway.title).lineLimit(1)
            } else {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain).focused($focused)
                    .onSubmit { focused = false }
                    .onExitCommand { draft = cutaway.title; focused = false }
                    .onChange(of: focused) { _, now in
                        if now { base = model.base } else { save() }
                    }
                    .help("Rename on the timeline")
                    .accessibilityLabel("Overlay name")
            }
        }
        .font(.headline)
        .onAppear { draft = cutaway.title }
        .onChange(of: cutaway.title) { _, title in if !focused { draft = title } }
    }

    private func save() {
        guard let started = base else { return }
        base = nil
        guard draft != cutaway.title else { return }
        model.timeline.rename(cutaway.id, to: draft, base: started)
        if Cutaway.cleanName(draft) == nil { draft = cutaway.title }
    }
}
