import AVFoundation
import EditDayCore
import EditDayMedia
import EditDayPipeline
import Foundation
import Observation

/// Owns the `AVPlayer` and the current `PreviewItem`; rebuilds it (debounced) as the project changes.
@MainActor @Observable
final class PlaybackController {
    let player = AVPlayer()
    private(set) var time: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    private(set) var hasItem = false
    private(set) var error: String?
    private(set) var isAtEnd = false
    var useProxies = false

    /// Kept alive while its player item plays (dropping it unregisters the captions).
    @ObservationIgnored private var item: PreviewItem?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var seekQueue = PlaybackSeekQueue()
    /// After a jump, until its picture is sure to come.
    @ObservationIgnored private var settling: Task<Void, Never>?
    /// While an edge is trimmed the player shows the frame at that edge; `time` (the playhead) stays put.
    private(set) var isTrimming = false
    @ObservationIgnored private var trimItem: PreviewItem?
    @ObservationIgnored private var trimTask: Task<Void, Never>?
    @ObservationIgnored private var trimFrame: Double?

    /// Called when a rebuilt edit replaced the one playing.
    @ObservationIgnored var installed: (() -> Void)?

    /// Draws with `grades` from now on, without rebuilding.
    func regrade(_ grades: GradeSet) {
        item?.regrade(grades)
        redrawIfPaused()
    }
    /// Steadies with `steady` from now on, without rebuilding; nil goes back to the edit's own.
    func resteady(_ steady: SteadySet?) {
        item?.resteady(steady)
        redrawIfPaused()
    }
    /// Shows `pictures` in place of what those overlays look like in the edit, also in the next one, until it is told otherwise.
    func show(live pictures: [String: LivePicture]) {
        live = pictures
        item?.show(live: pictures)
        redrawIfPaused()
    }
    @ObservationIgnored private var live: [String: LivePicture] = [:]
    /// Copies of the frames shown, for the scopes.
    func tapFrames(_ send: (@Sendable (FrameTap.Frame) -> Void)?) {
        item?.tapFrames(send)
        if send != nil { redrawIfPaused() }
    }
    /// While it plays the next frame shows the change; a new video composition would only make it stutter.
    private func redrawIfPaused() {
        regradedPlaying = player.rate != 0
        if !regradedPlaying { item?.redraw() }
    }
    /// The frame it stops on may have been drawn before the last change.
    @ObservationIgnored private var regradedPlaying = false

    init() {
        observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.hasItem, !self.isTrimming, !self.seekQueue.isSeeking, self.settling == nil || self.player.rate != 0 else { return }
                self.time = t.seconds.isFinite ? t.seconds : 0
                self.isAtEnd = self.duration > 0 && self.time >= self.duration && self.player.rate == 0
                self.isPlaying = self.player.rate != 0
                self.advanceSkipPreview()
            }
        }
    }

    /// Set while a moment plays as it would without a part of it.
    private(set) var skipPreview: SkipPreview?

    /// Plays around `range` as if it were cut, changing nothing, and returns to it. Anything else the user does ends it.
    func preview(without range: ClosedRange<Double>) {
        guard hasItem, let preview = SkipPreview(skipping: range, duration: duration) else { return }
        seek(to: preview.start)
        skipPreview = preview
        player.rate = 1
        isPlaying = true
    }

    private func advanceSkipPreview() {
        guard var preview = skipPreview, isPlaying else { return }
        let step = preview.step(at: time, interval: 1.0 / 30)
        switch step {
        case .play: break
        case .jump(let target):
            seek(to: target)  // ends the preview, which goes on after the part it skips
            skipPreview = preview
        case .stop:
            finish(preview)
        }
    }

    private func finish(_ preview: SkipPreview) {
        pause()
        seek(to: preview.skip.lowerBound)
    }

    func shutdown() {
        solo = nil
        task?.cancel()
        dropTrim()
        generation += 1
        player.pause()
        resetSeeks()
        player.replaceCurrentItem(with: nil)
        if let observer { player.removeTimeObserver(observer) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        observer = nil
        item = nil
        hasItem = false
    }

    /// Schedules a rebuild from the session's current content; stale results are discarded.
    /// The next rebuild keeps the playhead at the same output time instead of following its source moment (undo/redo).
    func holdPlayhead() { holdingPlayhead = true }
    /// An undo that only changed colours rebuilds nothing, so the next real rebuild must not hold the playhead for it.
    func releasePlayhead() { if !rebuilding { holdingPlayhead = false } }
    @ObservationIgnored private var holdingPlayhead = false
    @ObservationIgnored private var rebuilding = false

    /// Set in the Mixer to hear one row alone. Listening only: never saved or exported.
    @ObservationIgnored var solo: AudioSolo?

    func rebuild(session: ProjectSession, debounce: Bool = true) {
        generation += 1
        rebuilding = true
        let mine = generation
        let useProxies = useProxies, solo = solo
        task?.cancel()
        task = Task { [weak self] in
            if debounce {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            do throws(PipelineError) {
                let new = try await PreviewBuilder.makePlayerItem(session, useProxies: useProxies, solo: solo)
                guard let self, mine == self.generation else { return }
                self.install(new)
            } catch {
                guard let self, mine == self.generation else { return }
                self.clear(message: error.message)
            }
        }
    }

    private func clear(message: String) {
        rebuilding = false
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        isAtEnd = false
        skipPreview = nil
        dropTrim()
        resetSeeks()
        player.replaceCurrentItem(with: nil)
        item = nil
        hasItem = false
        isPlaying = false
        time = 0
        duration = 0
        error = message
    }

    private func install(_ new: PreviewItem) {
        // An edit during a skip preview, usually accepting it, ends it at its place.
        let shown = skipPreview, rate = shown == nil ? player.rate : 0
        if shown != nil { player.pause(); isPlaying = false }
        rebuilding = false
        defer { holdingPlayhead = false }
        var target = isTrimming || seekQueue.isSeeking || rate == 0 ? time : player.currentTime().seconds
        if let shown { target = shown.skip.lowerBound }
        if !target.isFinite { target = 0 }
        if let old = item, !holdingPlayhead { target = new.map.outputTime(mapping: target, from: old.map) }
        target = min(max(target, 0), new.duration)
        dropTrim()
        resetSeeks()
        new.show(live: live)
        player.replaceCurrentItem(with: new.playerItem)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: new.playerItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = self.duration
                self.isAtEnd = true
                self.isPlaying = false
                if let preview = self.skipPreview { self.finish(preview) }
            }
        }
        item = new
        hasItem = true
        error = nil
        duration = new.duration
        seek(to: target)
        if rate != 0 { player.rate = rate }
        installed?()
    }

    /// One decode in flight; newer scrub targets replace the queued target rather than cancel it.
    func seek(to t: Double, precise: Bool = true) {
        guard hasItem, t.isFinite, duration.isFinite else { return }
        skipPreview = nil
        endTrim(restoringFrame: false)
        let clamped = min(max(t, 0), duration)
        time = clamped
        isAtEnd = duration > 0 && clamped >= duration
        if let request = seekQueue.submit(time: clamped, precise: precise) { performSeek(request) }
    }

    private func performSeek(_ request: PlaybackSeekQueue.Request) {
        stopSettling()
        let tolerance = request.precise ? CMTime.zero : cm(0.1)
        player.seek(to: cm(request.time), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if let next = self.seekQueue.complete(id: request.id) { self.performSeek(next) } else if !self.seekQueue.isSeeking { self.settle(at: self.cm(request.time)) }
            }
        }
    }

    /// Makes sure that the picture of where a paused player jumped to comes.
    private func settle(at time: CMTime) {
        settling?.cancel()
        guard player.rate == 0, let shown = trimItem ?? item else { return }
        settling = Task { [weak self] in
            guard let self else { return }
            await shown.settle(self.player, at: time)
            if !Task.isCancelled { self.settling = nil }
        }
    }

    private func stopSettling() {
        settling?.cancel()
        settling = nil
    }

    // MARK: - Trimming

    /// Starts showing a trimmed edge. `make` builds footage the edit does not show yet (the clip's whole take);
    /// without it the edge is shown from the current edit.
    func beginTrim(_ make: (@MainActor () async throws(PipelineError) -> PreviewItem)? = nil) {
        guard hasItem else { return }
        dropTrim()
        pause()
        isTrimming = true
        guard let make else { return }
        trimTask = Task { [weak self] in
            guard let new = try? await make() else {
                self?.trimTask = nil
                return
            }
            guard let self, !Task.isCancelled, self.isTrimming else { return }
            self.trimTask = nil
            self.resetSeeks()
            self.trimItem = new
            self.player.replaceCurrentItem(with: new.playerItem)
            if let frame = self.trimFrame { self.showTrim(at: frame) }
        }
    }

    /// Shows the frame at `t` of the trim footage (or of the edit, when there is none).
    func showTrim(at t: Double) {
        guard isTrimming, t.isFinite else { return }
        trimFrame = t
        guard trimTask == nil else { return }
        let frame = min(max(t, 0), trimItem?.duration ?? duration)
        if let request = seekQueue.submit(time: frame, precise: true) { performSeek(request) }
    }

    /// Back to the edit at the playhead. A saved trim ends by itself when the new edit is installed.
    func endTrim(restoringFrame: Bool = true) {
        guard isTrimming else { return }
        let swapped = trimItem != nil
        dropTrim()
        resetSeeks()
        if swapped { player.replaceCurrentItem(with: item?.playerItem) }
        if restoringFrame { seek(to: time) }
    }

    private func dropTrim() {
        trimTask?.cancel()
        trimTask = nil
        trimItem = nil
        trimFrame = nil
        isTrimming = false
    }

    private func resetSeeks() {
        stopSettling()
        seekQueue.reset()
        player.currentItem?.cancelPendingSeeks()
    }

    func togglePlay() {
        guard hasItem else { return }
        endTrim()
        if player.rate != 0 {
            pause()
        } else {
            if isAtEnd || time >= duration - 0.00001 { seek(to: 0) }
            player.rate = 1
            isPlaying = true
        }
    }

    func pause() {
        skipPreview = nil
        player.pause()
        isPlaying = false
        if regradedPlaying { redrawIfPaused() }
    }

    /// L: play forward, doubling the rate on repeated presses (max 4×).
    func forward() {
        guard hasItem else { return }
        endTrim()
        skipPreview = nil
        let rate = player.rate
        player.rate = rate > 0 ? min(rate * 2, 4) : 1
        isPlaying = true
    }

    /// J: play backwards when the item supports it, otherwise step back one second.
    func backward() {
        endTrim()
        skipPreview = nil
        guard hasItem, let current = player.currentItem else { return }
        if current.canPlayReverse {
            let rate = player.rate
            player.rate = rate < 0 ? max(rate * 2, -4) : -1
            isPlaying = true
        } else {
            pause()
            seek(to: time - 1)
        }
    }

    private func cm(_ t: Double) -> CMTime { CMTime(seconds: t, preferredTimescale: 30_000) }
}
