import EditDayCore

extension TimelineModel {
    /// Zooms around the playhead, or the middle of the view when the playhead is off screen.
    func zoomStep(_ factor: Double) {
        guard let project else { return }
        let v = currentViewport, t = project.playback.time
        let x = v.x(at: t)
        zoom(by: factor, around: x >= 0 && x <= width ? t : v.time(at: width / 2))
    }

    /// Show the whole video.
    func fit() { viewport = nil }
}

extension TimelineModel {
    /// The zoom as 0 (whole video) ... 1 (most zoomed), for the toolbar slider.
    var zoomFraction: Double {
        guard let viewport else { return 0 }
        return viewport.zoomFraction(width: max(width, 1))
    }

    /// Moves the zoom to a slider position, keeping the playhead (or the middle of the view) in place.
    func setZoomFraction(_ fraction: Double) {
        guard let project else { return }
        let v = currentViewport, t = project.playback.time
        let x = v.x(at: t)
        let anchor = x >= 0 && x <= width ? t : v.time(at: width / 2)
        let next = v.withZoomFraction(fraction, width: max(width, 1), anchor: anchor)
        viewport = next.pixelsPerSecond * next.duration <= width ? nil : clampedViewport(next)
    }

    /// The span of everything selected, in output seconds.
    var selectionRange: ClosedRange<Double>? {
        let ranges = selection.targets.compactMap { range(of: $0) }
        guard let lo = ranges.map(\.lowerBound).min(), let hi = ranges.map(\.upperBound).max() else { return nil }
        return lo...hi
    }

    /// ⇧Z: fill the view with the selection.
    func zoomToSelection() {
        guard let project, let range = selectionRange else { return }
        let next = TimelineViewport.showing(range, duration: project.content.duration, width: max(width, 1))
        viewport = next.pixelsPerSecond * next.duration <= width ? nil : clampedViewport(next)
    }
}
