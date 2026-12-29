import EditDayCore
import EditDayPipeline
import Foundation

struct OverlayKeyContext {
    let editing: OverlayKeyframeEditing
    let keys: [OverlayKeyframe]
    let localTime: Double?
    let fallback: OverlayTransform

    var transform: OverlayTransform {
        OverlayKeyframe.value(at: localTime ?? 0, keys: keys, fallback: fallback)
    }
    var index: Int? { localTime.flatMap { editing.index(at: $0, keys: keys) } }
    var times: [Double] { editing.visible(keys).map(editing.outputTime) }
}

extension ProjectModel {
    func overlayContext(id: String) -> OverlayKeyContext? {
        guard let clip = content.editing.cutaways.first(where: { $0.id == id }),
              let cutaway = content.inputs.project.cutaways.first(where: { $0.id == id }) else { return nil }
        let grid = timeline.frames
        let editing = OverlayKeyframeEditing(start: clip.outputStart, end: clip.outputEnd, offset: clip.mediaOffset, grid: grid)
        return OverlayKeyContext(editing: editing, keys: KeyframeCurve.ordered(cutaway.transformKeyframes ?? []),
            localTime: editing.localTime(frame: grid.frame(at: playback.time)),
            fallback: cutaway.transform.flatMap { $0.isValid ? $0 : nil } ?? OverlayTransform())
    }

    func saveOverlayKeys(_ keys: [OverlayKeyframe], id: String, base: EditBase, finished: ((Bool) -> Void)? = nil) {
        Task {
            let ok = await commit { session throws(PipelineError) in
                try await session.setOverlayKeyframes(id: id, keys: keys, expected: base)
            }
            finished?(ok)
        }
    }

    /// Both canvas handles and Inspector controls use this edit path.
    func editOverlayTransform(_ transform: OverlayTransform, id: String, context: OverlayKeyContext, base: EditBase,
                              finished: ((Bool) -> Void)? = nil) {
        guard transform.isValid else { finished?(false); return }
        if context.keys.isEmpty {
            Task {
                let ok = await commit { session throws(PipelineError) in
                    try await session.setOverlayTransform(id: id, transform: transform, expected: base)
                }
                finished?(ok)
            }
        } else if let time = context.localTime {
            saveOverlayKeys(context.editing.setting(transform, at: time, keys: context.keys), id: id, base: base, finished: finished)
        } else { finished?(false) }
    }

    func insertOverlayKeyframe(id: String) {
        guard let context = overlayContext(id: id), let time = context.localTime else { return }
        saveOverlayKeys(context.editing.setting(context.transform, at: time, keys: context.keys), id: id, base: base)
    }
}

extension ProjectModel {
    func moveOverlayKeyframe(id: String, at time: Double, to newTime: Double) {
        guard let context = overlayContext(id: id),
              let key = context.editing.visible(context.keys).first(where: { abs(context.editing.outputTime($0) - time) < 1e-6 }) else { return }
        let keys = context.editing.moving(from: key.time, toOutput: newTime, keys: context.keys)
        if keys != context.keys { saveOverlayKeys(keys, id: id, base: base) }
    }
}

extension ProjectModel {
    func removeOverlayKeyframe(id: String, at time: Double) {
        guard let context = overlayContext(id: id),
              let key = context.editing.visible(context.keys).first(where: { abs(context.editing.outputTime($0) - time) < 1e-6 }) else { return }
        saveOverlayKeys(context.keys.filter { $0 != key }, id: id, base: base)
    }

    /// ⌫ on a selected keyframe diamond. Returns false when none is selected.
    @discardableResult
    func deleteSelectedKeyframe() -> Bool {
        guard let ref = timeline.selectedKeyframe else { return false }
        timeline.selectedKeyframe = nil
        switch ref.kind {
        case .zoom: removeZoomKeyframe(cutID: ref.clipID, at: ref.time)
        case .overlay: removeOverlayKeyframe(id: ref.clipID, at: ref.time)
        case .camera: removeCameraStop(id: ref.clipID, at: ref.time)
        }
        return true
    }
}
