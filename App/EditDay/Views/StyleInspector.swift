import SwiftUI

/// Inspector → Style: how the captions look. Presets and a font picker come with S5; these are the current controls.
struct StyleInspector: View {
    @Bindable var model: ProjectModel
    /// Snapshot mode: no ScrollView (ImageRenderer draws none).
    var still = false

    var body: some View {
        if still {
            Color.clear.overlay(alignment: .top) { content }.clipped()
        } else {
            ScrollView { content }
        }
    }

    private var content: some View {
        let style = model.content.inputs.style
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("CAPTIONS").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if model.pendingWordEdits > 0 { ProgressView().controlSize(.small).accessibilityLabel("Updating captions") }
            }
            ValueStepper(title: "Size", value: style.size, range: 0.02...0.10, step: 0.002,
                         format: { $0.formatted(.percent.precision(.fractionLength(1))) },
                         onChange: { model.setCaptionAppearance(size: $0) })
            ValueStepper(title: "Height", value: style.centerY, range: 0.1...0.9, step: 0.025,
                         format: { $0.formatted(.percent.precision(.fractionLength(1))) },
                         onChange: { model.setCaptionAppearance(centerY: $0) })
            HStack {
                Text("Font").font(.system(size: 12))
                Spacer(minLength: 8)
                Text(style.font).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Text("Applies to every caption in the project.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
