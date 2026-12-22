import EditDayCore
import EditDayPipeline
import Foundation

/// The camera path and marks of one photo or video overlay, at a time.
struct CameraContext {
    let id: String
    let editing: CameraKeyframeEditing
    let keys: [CameraKeyframe]
    let highlights: [PictureHighlight]
    /// The playhead in the overlay's own seconds; nil when it is off the clip.
    let localTime: Double?
    /// Width / height of the frame the picture is shown in.
    let frameAspect: Double
    let crop: NormalizedRect?

    var view: CameraView { CameraKeyframe.value(at: localTime ?? editing.clip.offset, keys: keys) ?? CameraView() }
    var index: Int? { localTime.flatMap { editing.index(at: $0, keys: keys) } }
    /// The key the move away from the stop at the playhead starts on; it holds that move's interpolation.
    var leaving: Int? {
        guard index != nil else { return nil }
        return localTime.flatMap { editing.stop(at: $0, keys: keys)?.upperBound }
    }
    var times: [Double] { editing.visible(keys).map { editing.outputTime($0.time) } }
    /// A move can only be changed where it can be seen; a static view always can.
    var canLook: Bool { keys.count < 2 || localTime != nil }
}

extension ProjectModel {
    /// Nil for motion graphics and clips that are not on screen. `now` overrides the playhead (snapshots).
    func cameraContext(id: String, now: Double? = nil) -> CameraContext? {
        guard let clip = content.timeline.cutaways.first(where: { $0.id == id }),
              let cutaway = content.inputs.project.cutaways.first(where: { $0.id == id }),
              cutaway.kind == .photo || cutaway.kind == .video else { return nil }
        let grid = timeline.frames
        let editing = OverlayKeyframeEditing(start: clip.outputStart, end: clip.outputEnd, offset: clip.mediaOffset, grid: grid)
        let canvas = Double(content.timeline.width) / Double(max(1, content.timeline.height))
        let box = clip.placement.box
        return CameraContext(id: id, editing: CameraKeyframeEditing(clip: editing),
            keys: KeyframeCurve.ordered(cutaway.camera ?? []), highlights: cutaway.highlights ?? [],
            localTime: editing.localTime(frame: grid.frame(at: now ?? playback.time)),
            frameAspect: box.height > 0 ? canvas * box.width / box.height : canvas, crop: clip.validCrop)
    }

    func saveCamera(_ keys: [CameraKeyframe], id: String, base: EditBase) {
        timeline.commit { session throws(PipelineError) in
            try await session.setCamera(id: id, keys: keys, expected: base)
        }
    }

    func saveHighlights(_ marks: [PictureHighlight], id: String, base: EditBase) {
        timeline.commit { session throws(PipelineError) in
            try await session.setHighlights(id: id, highlights: marks, expected: base)
        }
    }

    /// The diamond button: adds a stop with the current view at the playhead, or removes the one there.
    func toggleCameraStop(_ context: CameraContext) {
        playback.pause()
        if context.index != nil, let time = context.localTime, let stop = context.editing.stop(at: time, keys: context.keys) {
            var keys = context.keys
            keys.removeSubrange(stop)
            saveCamera(keys, id: context.id, base: base)
        } else if let time = context.localTime {
            saveCamera(context.editing.addingStop(context.view, at: time, keys: context.keys), id: context.id, base: base)
        }
    }

    func moveCameraStop(id: String, at time: Double, to newTime: Double) {
        guard let context = cameraContext(id: id), let key = cameraKey(context, atOutput: time) else { return }
        let keys = context.editing.moving(from: key.time, toOutput: newTime, keys: context.keys)
        if keys != context.keys { saveCamera(keys, id: id, base: base) }
    }

    func removeCameraStop(id: String, at time: Double) {
        guard let context = cameraContext(id: id), let key = cameraKey(context, atOutput: time) else { return }
        saveCamera(context.keys.filter { $0 != key }, id: id, base: base)
    }

    private func cameraKey(_ context: CameraContext, atOutput time: Double) -> CameraKeyframe? {
        context.editing.visible(context.keys).first { abs(context.editing.outputTime($0.time) - time) < 1e-6 }
    }
}
