import EditDayCore
import EditDayPipeline
import SwiftUI

/// Draft both times, then apply once. Focusing a field captures the strict edit base.
struct ClipFadeControls: View {
    let title: String
    let value: ClipFades?
    let base: EditBase
    var still = false
    let apply: (ClipFades, EditBase) -> Void
    @State private var draft = ClipFades()
    @State private var started: EditBase?
    @FocusState private var focused: Bool
    private var current: ClipFades { value.flatMap { $0.isValid ? $0 : nil } ?? ClipFades() }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold))
            HStack(spacing: 6) {
                field("In", \.fadeIn)
                field("Out", \.fadeOut)
                Text("s").font(.caption).foregroundStyle(.secondary)
                if !still {
                    Button("Apply") {
                        apply(draft, started ?? base)
                        started = nil
                    }
                    .disabled(!draft.isValid || draft == current)
                }
            }
            Text("0 = off · 0–10 seconds").font(.caption2).foregroundStyle(.secondary)
        }
        .onAppear { draft = current }
        .onChange(of: value) { if started == nil { draft = current } }
        .onChange(of: focused) { if focused, started == nil { started = base } }
    }
    private func field(_ label: String, _ key: WritableKeyPath<ClipFades, Double>) -> some View {
        HStack(spacing: 3) {
            Text(label).font(.caption)
            if still { Text(String(format: "%.1f", current[keyPath: key])).font(.caption.monospacedDigit()) }
            else {
                TextField(label, value: Binding(get: { draft[keyPath: key] }, set: {
                    if started == nil { started = base }
                    draft[keyPath: key] = $0
                }), format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder).frame(width: 48).focused($focused)
                .accessibilityLabel(title + " fade " + label.lowercased() + " seconds")
            }
        }
    }
}
