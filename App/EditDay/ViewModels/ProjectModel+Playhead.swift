import EditDayCore
import EditDayPipeline
import Foundation

/// What is on screen at the playhead, and the way to the next caption that a platform would cover.
extension ProjectModel {
    func visitCaptionViolation(for platform: Platform.ID, forward: Bool) {
        guard let time = CaptionSafeZoneNavigation.destination(
            in: captionViolations[platform] ?? [], at: playback.time, forward: forward) else { return }
        playback.pause()
        playback.seek(to: time)
        timeline.follow(time)
    }

    func caption(at t: Double) -> CaptionItem? {
        content.shownCaptions.first { t >= $0.outputStart && t < $0.outputEnd }
    }

    var currentCaptionRect: NormalizedRect? {
        guard let c = caption(at: playback.time), captionRects.indices.contains(c.id) else { return nil }
        return captionRects[c.id]
    }

    /// Canvas frames of the graphics showing now that are not plain full-frame backgrounds.
    var currentGraphicRects: [NormalizedRect] {
        content.timeline.cutaways.compactMap { layer in
            guard let whole = layer.visibleFootprint(atOutput: playback.time) else { return nil }
            // A text card is see-through around its text.
            guard let text = textCards.outlines[layer.id], let transform = overlayContext(id: layer.id)?.transform else { return whole }
            return GraphicFootprint.bounds(GraphicFootprint.rect(text, of: layer.placement.box, transform), of: layer.placement.box, transform, pivot: layer.pivot)
        }
    }

    var currentWord: Int? {
        guard playback.isPlaying || playback.time > 0 else { return nil }
        return content.wordIndex(atOutput: playback.time)
    }
}
