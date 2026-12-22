import EditDayCore
import EditDayPipeline
import SwiftUI

/// `picture-editor`: the inspector of a photo or video overlay with a camera move and marks, its clip on the timeline,
/// and the "Extract Audio…" sheet. The edits go through the session, on a scratch copy.
extension SnapshotKind {
    /// Assets that really are in the scratch copy: linked ones count as outside the project and are not shown.
    static func copyAssets(of dir: URL) throws {
        let assets = dir.appendingPathComponent("assets")
        guard let original = try? FileManager.default.destinationOfSymbolicLink(atPath: assets.path) else { return }
        try FileManager.default.removeItem(at: assets)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: original), to: assets)
    }

    @MainActor
    static func pictureEditor(_ model: ProjectModel, select: String?) async throws -> AnyView {
        let clips = model.content.timeline.cutaways.filter { $0.kind == "photo" || $0.kind == "video" }
        guard let clip = clips.first(where: { select == nil || $0.id == select }),
              let context = model.cameraContext(id: clip.id, now: clip.outputStart), let range = context.editing.visibleRange
        else { throw PipelineError.user("picture-editor: no photo or video overlay") }
        let keys = CameraPreset.tabletop.keys(over: range), t0 = range.lowerBound
        let marks = [
            PictureHighlight(id: "a", rect: NormalizedRect(x: 0.3, y: 0.3, width: 0.3, height: 0.2), start: t0),
            PictureHighlight(id: "b", shape: .underline, rect: NormalizedRect(x: 0.2, y: 0.6, width: 0.4, height: 0.05),
                             start: t0 + 0.3, end: range.upperBound, color: "#0A84FF"),
            PictureHighlight(id: "c", shape: .spotlight, rect: NormalizedRect(x: 0.6, y: 0.7, width: 0.3, height: 0.2), start: t0),
        ]
        let id = clip.id
        for step in 0..<2 {
            let base = model.base
            guard await model.commit({ s throws(PipelineError) in
                step == 0 ? try await s.setCamera(id: id, keys: keys, expected: base)
                    : try await s.setHighlights(id: id, highlights: marks, expected: base)
            }) else { throw PipelineError.user(model.errorMessage ?? "picture-editor failed") }
        }
        model.timeline.selected = .graphic(id)
        if let cutaway = model.content.inputs.project.cutaways.first(where: { $0.id == id }) {
            _ = await OverlayPicture.load(cutaway, in: model.directory)
        }
        let now = clip.outputStart + clip.duration * 0.45
        model.timeline.width = 700
        model.timeline.viewport = TimelineViewport(duration: model.content.duration, pixelsPerSecond: 500 / clip.duration,
                                                   origin: max(0, clip.outputStart - clip.duration * 0.1))
        await LinkedWaveformView.preload(timeline: model.content.timeline, projectDir: model.directory)
        let sounds = [DetectedSound(start: 1.2, end: 1.9, peakDB: -12, toneHz: 1318), DetectedSound(start: 2.4, end: 2.5, peakDB: -20),
                      DetectedSound(start: 3.1, end: 3.6, peakDB: -30, toneHz: 640)]
        let request = AudioExtractRequest(source: .clip(.graphic(id)), title: "IMG_4593 a long file name from the camera roll.MOV",
                                          file: model.directory, part: 1...4.2)
        return AnyView(HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 24) {
                TimelinePanel(model: model, still: now)
                ExtractAudioSheet(timeline: model.timeline, request: request, still: sounds)
                    .background(Surface.panel, in: RoundedRectangle(cornerRadius: 12))
                Spacer(minLength: 0)
            }
            .frame(width: 740)
            Divider()
            InspectorView.snapshot(tab: .selection) { SelectionInspector(model: model, still: true, now: now) }
                .frame(width: 284)
        }
        .frame(width: 1024, height: 1320, alignment: .top))
    }
}
