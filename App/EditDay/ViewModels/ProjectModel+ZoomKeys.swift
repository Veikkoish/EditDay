import EditDayCore
import EditDayPipeline
import Foundation

struct ZoomKeyContext {
    let entry: TimelineMap.Entry
    let grid: FrameGrid
    let keys: [ZoomKeyframe]
    let sourceTime: Double?

    var visible: [ZoomKeyframe] { ZoomKeyframeEditing.visible(keys, in: entry) }
    var index: Int? {
        guard let sourceTime else { return nil }
        return ZoomKeyframeEditing.keyIndex(at: sourceTime, keys: keys, speed: entry.speed, grid: grid)
    }
    var scale: Double { ZoomKeyframe.scale(at: sourceTime ?? entry.sourceIn, keys: keys) }

    func outputTime(_ key: ZoomKeyframe) -> Double { entry.output(atSource: key.sourceTime) }
}

extension ProjectModel {
    func zoomContext(cutID: String) -> ZoomKeyContext? {
        guard let entry = content.map.entries.first(where: { $0.cutID == cutID }) else { return nil }
        let cut = TimelineBuilder.effectiveCuts(content.inputs.project).first { $0.id == cutID }
        let grid = timeline.frames
        let frame = grid.frame(at: playback.time)
        return ZoomKeyContext(entry: entry, grid: grid, keys: ZoomKeyframe.ordered(cut?.zoomKeyframes ?? []),
                              sourceTime: ZoomKeyframeEditing.sourceTime(frame: frame, entry: entry, grid: grid))
    }

    func saveZoomKeys(_ keys: [ZoomKeyframe], cutID: String, base: EditBase) {
        Task {
            _ = await commit { session throws(PipelineError) in
                try await session.setZoomKeyframes(cutID: cutID, keys: keys, expected: base)
            }
        }
    }

    func insertZoomKeyframe(cutID: String) {
        guard let context = zoomContext(cutID: cutID), let time = context.sourceTime else { return }
        let keys = ZoomKeyframeEditing.setting(context.scale, at: time, keys: context.keys,
                                               speed: context.entry.speed, grid: context.grid)
        saveZoomKeys(keys, cutID: cutID, base: base)
    }
}
