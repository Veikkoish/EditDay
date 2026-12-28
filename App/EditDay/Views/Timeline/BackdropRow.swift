import EditDayCore
import EditDayPipeline
import SwiftUI

extension ProjectModel {
    /// Shows V1 clips whole or filling the frame; nil = all of them. One undo step.
    func fitPictures(_ ids: [String]?, _ fits: Bool, blur: Double? = nil) {
        let base = base
        playback.pause()
        Task { _ = await commit { session throws(PipelineError) in try await session.fitPictures(ids, fits, blur: blur, expected: base).snapshot } }
    }
}

/// A blurred copy of the picture around the selected V1 clip(s). Its strength is drafted locally and saved on release.
struct BackdropRow: View {
    let model: ProjectModel
    /// The selected clips; `cut` is the one shown.
    let ids: [String]
    let cut: Cut
    /// Where the clip plays, in milliseconds.
    let range: Range<Int>
    var still = false
    @State private var draft: Double?

    private var blur: Double? { cut.backdrop?.blur }
    private var all: [Cut] { TimelineBuilder.effectiveCuts(model.content.inputs.project) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            InspectorSwitch("Blurred picture around it", isOn: blur != nil, still: still) {
                model.setClipPicture(ids, ClipPictureChange(blur: $0 ? ClipBackdrop.defaultStrength : 0))
            }
            .help("A blurred, darker copy of the clip instead of black, where the picture does not cover the video")
            if let blur {
                InspectorSlider(title: "Blur", value: draft ?? blur, range: ClipBackdrop.range,
                                text: (draft ?? blur).formatted(.percent.precision(.fractionLength(0))), still: still,
                                change: { draft = ($0 * 100).rounded() / 100 }, end: commit)
                if let hint { Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if all.count > 1, !still {
                    Button("Apply to All Clips") { model.setClipPicture(all.map(\.id), ClipPictureChange(blur: blur)) }
                        .controlSize(.small).disabled(all.allSatisfy { $0.backdrop?.blur == blur })
                }
            }
        }
        .disabled(model.timeline.committing || model.timeline.isLocked(.picture(cut.id)))
        .onChange(of: cut) { draft = nil }
        .onChange(of: model.timeline.committing) { _, committing in if !committing { draft = nil } }
    }

    private var hint: String? {
        switch model.content.background(range) {
        case .cutout: return "Not shown: the cutout has a background of its own."
        case .hidden, .mixed: return nil
        case .recorded:
            let layout = model.content.timeline.compositionSection(atMs: range.lowerBound)
            let covers = cut.crop?.fits != true && cut.transform?.isIdentity != false && layout.map { $0.scale == 1 } != false
            return covers ? "The picture covers the video, so nothing is around it. Turn on Show whole picture, or make it smaller." : nil
        }
    }

    private func commit() {
        guard let strength = draft, strength != blur else { draft = nil; return }
        model.setClipPicture(ids, ClipPictureChange(blur: strength))
    }
}
