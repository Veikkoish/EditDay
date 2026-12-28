import EditDayCore
import EditDayPipeline
import SwiftUI

/// How long a freeze frame lasts. The slider is drafted locally and saved on release.
struct FreezeLengthRow: View {
    let model: ProjectModel
    let ids: [String]
    let seconds: Double
    var still = false
    @State private var draft: (seconds: Double, base: EditBase)?

    /// Longer ones are made by dragging the clip's edge or in `eday`.
    private static let slider = 0.2...10.0
    private var shown: Double { draft?.seconds ?? seconds }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Freeze Frame").font(.callout.weight(.semibold))
                Spacer()
                Text(String(format: "%.1f s", shown)).font(.system(size: 12, weight: .medium).monospacedDigit())
            }
            if still { Capsule().fill(.quaternary).frame(height: 4) } else {
                Slider(value: Binding(get: { min(max(shown, Self.slider.lowerBound), Self.slider.upperBound) }, set: {
                    draft = (($0 * 10).rounded() / 10, draft?.base ?? model.base)
                }), in: Self.slider) { editing in
                    guard !editing, let done = draft else { return }
                    draft = nil
                    if abs(done.seconds - seconds) > 0.01 { model.timeline.setFreezeLength(done.seconds, ids: ids, base: done.base) }
                }
                .accessibilityLabel("Freeze frame length")
            }
            Text("The picture stands still without sound. Music and voice-overs go on.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .disabled(model.timeline.committing)
    }
}

/// Makes stills from the selected clip, in the Timing group.
struct FreezeButtons: View {
    let timeline: TimelineModel
    let cutID: String

    var body: some View {
        HStack(spacing: 6) {
            Button("Freeze Frame") { timeline.freezeFrame() }.disabled(!timeline.canFreeze).help("Hold the picture at the playhead (F)")
            Button("Hold Last Picture") { timeline.freezeFrame(.end(of: cutID)) }.help("Hold the last picture of this clip, after it")
        }
        .controlSize(.small).disabled(timeline.committing)
    }
}
