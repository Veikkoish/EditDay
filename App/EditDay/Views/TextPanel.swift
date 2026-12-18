import EditDayPipeline
import SwiftUI

/// The Text tab: presets that add a `text-card` motion piece at the playhead (one strict edit) and select it, so the
/// Inspector opens its motion editor for size, position, color and box.
struct TextPanel: View {
    let model: ProjectModel
    var still = false
    @State private var text = ""

    private var hasFootage: Bool { !model.content.map.entries.isEmpty }
    private var busy: Bool { model.timeline.committing }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Text").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                if still {
                    StillField(text: text)
                } else {
                    TextField("Leave empty to use the preset's sample", text: $text)
                        .textFieldStyle(.roundedBorder).controlSize(.small)
                }
            }
            VStack(spacing: 6) {
                ForEach(TextCardPreset.all) { preset in
                    Button { model.timeline.addText(preset, text: text.isEmpty ? preset.sample : text) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "textformat").frame(width: 18).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(preset.name).font(.system(size: 13, weight: .semibold))
                                Text(preset.hint).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Text("Add").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasFootage || busy)
                    .help("Add a \(preset.name.lowercased()) card for 3 s at the playhead")
                }
            }
            Text(hasFootage
                 ? "A card lasts 3 s from the playhead. Click it on the timeline to change its size, position, color or box in the Inspector."
                 : "Import footage first: text cards sit on the timeline at the playhead.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
    }
}
