import AVFoundation
import EditDayCore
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

    init() {
        observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.hasItem, !self.seekQueue.isSeeking else { return }
                self.time = t.seconds.isFinite ? t.seconds : 0
                self.isAtEnd = self.duration > 0 && self.time >= self.duration && self.player.rate == 0
                self.isPlaying = self.player.rate != 0
            }
        }
    }

    func shutdown() {
        task?.cancel()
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
    @ObservationIgnored private var holdingPlayhead = false

    func rebuild(session: ProjectSession, debounce: Bool = true) {
        generation += 1
        let mine = generation
        let useProxies = useProxies
        task?.cancel()
        task = Task { [weak self] in
            if debounce {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            do throws(PipelineError) {
                let new = try await PreviewBuilder.makePlayerItem(session, useProxies: useProxies)
                guard let self, mine == self.generation else { return }
                self.install(new)
            } catch {
                guard let self, mine == self.generation else { return }
                self.clear(message: error.message)
            }
        }
    }

    private func clear(message: String) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        isAtEnd = false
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
        let rate = player.rate
        defer { holdingPlayhead = false }
        var target = seekQueue.isSeeking || rate == 0 ? time : player.currentTime().seconds
        if !target.isFinite { target = 0 }
        if let old = item, !holdingPlayhead { target = new.map.outputTime(mapping: target, from: old.map) }
        target = min(max(target, 0), new.duration)
        resetSeeks()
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
            }
        }
        item = new
        hasItem = true
        error = nil
        duration = new.duration
        seek(to: target)
        if rate != 0 { player.rate = rate }
    }

    /// One decode in flight; newer scrub targets replace the queued target rather than cancel it.
    func seek(to t: Double, precise: Bool = true) {
        guard hasItem, t.isFinite, duration.isFinite else { return }
        let clamped = min(max(t, 0), duration)
        time = clamped
        isAtEnd = duration > 0 && clamped >= duration
        if let request = seekQueue.submit(time: clamped, precise: precise) { performSeek(request) }
    }

    private func performSeek(_ request: PlaybackSeekQueue.Request) {
        let tolerance = request.precise ? CMTime.zero : cm(0.1)
        player.seek(to: cm(request.time), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if let next = self.seekQueue.complete(id: request.id) { self.performSeek(next) }
            }
        }
    }

    private func resetSeeks() {
        seekQueue.reset()
        player.currentItem?.cancelPendingSeeks()
    }

    func togglePlay() {
        guard hasItem else { return }
        if player.rate != 0 {
            pause()
        } else {
            if isAtEnd || time >= duration - 0.00001 { seek(to: 0) }
            player.rate = 1
            isPlaying = true
        }
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    /// L: play forward, doubling the rate on repeated presses (max 4×).
    func forward() {
        guard hasItem else { return }
        let rate = player.rate
        player.rate = rate > 0 ? min(rate * 2, 4) : 1
        isPlaying = true
    }

    /// J: play backwards when the item supports it, otherwise step back one second.
    func backward() {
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
