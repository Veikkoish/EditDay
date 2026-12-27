import EditDayCore
import EditDayPipeline
import SwiftUI

/// Fade in and out, 0–10 s. The slider is finer near zero. Each saves once, on release.
struct ClipFadeControls: View {
    let title: String
    let value: ClipFades?
    let base: EditBase
    var still = false
    let apply: (ClipFades, EditBase) -> Void
    @State private var draft: ClipFades?
    @State private var started: EditBase?
    private var current: ClipFades { value.flatMap { $0.isValid ? $0 : nil } ?? ClipFades() }

    var body: some View {
        InspectorSection(title) {
            slider("In", \.fadeIn)
            slider("Out", \.fadeOut)
        }
        .onChange(of: value) { draft = nil }
    }

    private func slider(_ label: String, _ key: WritableKeyPath<ClipFades, Double>) -> some View {
        let seconds = (draft ?? current)[keyPath: key]
        return InspectorSlider(title: label, value: (seconds / 10).squareRoot(), range: 0...1,
                               text: "\(seconds.formatted(.number.precision(.fractionLength(0...2)))) s", still: still, labelWidth: 64, change: { part in
            if started == nil { started = base }
            var next = draft ?? current
            next[keyPath: key] = (part * part * 100).rounded() / 10
            draft = next
        }, end: {
            if let draft, draft != current { apply(draft, started ?? base) } else { draft = nil }
            started = nil
        })
        .help("\(title) \(label.lowercased()), 0 to 10 seconds")
    }
}
