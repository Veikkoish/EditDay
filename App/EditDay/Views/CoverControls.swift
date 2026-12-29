import EditDayCore
import EditDayPipeline
import SwiftUI

extension ProjectModel {
    /// Whether there is a picture at the playhead.
    var canUseFrameAsCover: Bool { timeline.drag == nil && !content.map.entries.isEmpty }

    /// Makes the frame at the playhead the cover.
    func useFrameAsCover() {
        guard canUseFrameAsCover else { return }
        let time = playback.time, base = base
        playback.pause()
        Task {
            guard await commit({ session throws(PipelineError) in try await session.setCover(at: time, expected: base) }) else { return }
            statusLine = "This frame is the cover. Export saves it beside the video."
        }
    }

    func removeCover() {
        let base = base
        Task { _ = await commit { session throws(PipelineError) in try await session.removeCover(expected: base) } }
    }
}

/// The cover in the export sheet: what it shows, and choosing or removing it.
struct CoverControls: View {
    let model: ProjectModel
    @State var picture: CGImage?

    var body: some View {
        let place = model.content.cover, format = model.content.inputs.project.format
        VStack(alignment: .leading, spacing: 8) {
            Text("Cover").font(.subheadline.weight(.semibold))
            HStack(alignment: .top, spacing: 12) {
                if place != nil {
                    ZStack {
                        Rectangle().fill(.quaternary)
                        if let picture { Image(decorative: picture, scale: 1).resizable().scaledToFit() }
                    }
                    .frame(width: 96 * CGFloat(format.width) / CGFloat(max(format.height, 1)), height: 96)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel("Cover")
                }
                VStack(alignment: .leading, spacing: 8) {
                    if let place {
                        Text("The frame at \(place.time.formatted(.number.precision(.fractionLength(1)))) s. It is saved as a picture beside the video.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button("Use Frame at Playhead") { model.useFrameAsCover() }.disabled(!model.canUseFrameAsCover)
                        if place != nil { Button("Remove") { model.removeCover() } }
                    }
                }
            }
        }
        .task(id: "\(model.version) \(place?.time ?? -1)") {
            guard place != nil else { return picture = nil }
            let drawn = try? await CoverPicture.image(content: model.content)
            if !Task.isCancelled { picture = drawn }
        }
    }
}
