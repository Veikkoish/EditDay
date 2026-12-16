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
    private(set) var note: String?
    private(set) var error: String?

    /// Kept alive while its player item plays (dropping it unregisters the captions).
    @ObservationIgnored private var item: PreviewItem?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var observer: Any?

    init() {
        observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.hasItem else { return }
                self.time = t.seconds.isFinite ? t.seconds : 0
                self.isPlaying = self.player.rate != 0
            }
        }
    }

    func shutdown() {
        task?.cancel()
        generation += 1
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        item = nil
        hasItem = false
    }

    /// Schedules a rebuild from the session's current content; stale results are discarded.
    func rebuild(session: ProjectSession, debounce: Bool = true) {
        generation += 1
        let mine = generation
        task?.cancel()
        task = Task { [weak self] in
            if debounce {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            do throws(PipelineError) {
                let new = try await PreviewBuilder.makePlayerItem(session)
                guard let self, mine == self.generation else { return }
                self.install(new)
            } catch {
                guard let self, mine == self.generation else { return }
                self.clear(message: error.message)
            }
        }
    }

    private func clear(message: String) {
        player.replaceCurrentItem(with: nil)
        item = nil
        hasItem = false
        isPlaying = false
        time = 0
        duration = 0
        note = nil
        error = message
    }

    private func install(_ new: PreviewItem) {
        let rate = player.rate
        var target = player.currentTime().seconds
        if !target.isFinite { target = 0 }
        if let old = item { target = new.map.outputTime(mapping: target, from: old.map) }
        target = min(max(target, 0), new.duration)
        player.replaceCurrentItem(with: new.playerItem)
        item = new
        hasItem = true
        error = nil
        duration = new.duration
        note = new.playsAtRawLevel ? "Preview plays at the raw level; the render is louder" : nil
        time = target
        player.seek(to: cm(target), toleranceBefore: .zero, toleranceAfter: .zero)
        if rate != 0 { player.rate = rate }
    }

    func seek(to t: Double) {
        guard hasItem else { return }
        let clamped = min(max(t, 0), duration)
        time = clamped
        player.seek(to: cm(clamped), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePlay() {
        guard hasItem else { return }
        if player.rate != 0 {
            pause()
        } else {
            if time >= duration - 0.05 { seek(to: 0) }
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
