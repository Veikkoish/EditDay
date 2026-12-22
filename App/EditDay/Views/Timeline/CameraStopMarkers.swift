import EditDayCore
import SwiftUI

/// Camera stops on an overlay clip: click seeks, drag moves in time, ⌫ removes the selected one.
struct CameraStopMarkers: View {
    let model: ProjectModel
    let block: CutawayBlock
    let viewport: TimelineViewport
    let selected: Bool

    var body: some View {
        if let context = model.cameraContext(id: block.id) {
            let grid = model.timeline.frames
            KeyframeTimelineMarkers(times: context.times, start: block.range.lowerBound,
                pixelsPerSecond: viewport.pixelsPerSecond, now: model.playback.time, grid: grid, dimmed: !selected,
                seek: { model.timeline.seekFrame(grid.frame(at: $0)) },
                selectedTime: model.timeline.selectedKeyframe.flatMap { $0.kind == .camera && $0.clipID == block.id ? $0.time : nil },
                select: { model.timeline.selectedKeyframe = KeyframeRef(kind: .camera, clipID: block.id, time: $0) },
                move: { model.moveCameraStop(id: block.id, at: $0, to: $1) }, style: .cameraStop)
        }
    }
}
