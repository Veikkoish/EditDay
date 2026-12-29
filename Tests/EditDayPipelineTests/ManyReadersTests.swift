@preconcurrency import AVFoundation
import EditDayCore
import EditDayVision
import Foundation
import Testing
@testable import EditDayMedia
@testable import EditDayPipeline

/// Everything that reads media at the same time, as a busy app does. A read that waits on one of Swift's own threads, as many times as
/// the Mac has cores, leaves AVFoundation no thread to deliver on: nothing in the process moves again.
@Suite(.heavyMedia) struct ManyReadersTests {
    /// Fails by ending the process: with Swift's threads all waiting, neither a time limit nor another test could say so.
    private final class Watchdog: Sendable {
        private let done = DispatchSemaphore(value: 0)
        init(seconds: Int) {
            Thread.detachNewThread { [done] in
                if done.wait(timeout: .now() + .seconds(seconds)) == .timedOut { fatalError("reading media hangs: more than \(seconds) s") }
            }
        }
        func stop() { done.signal() }
    }

    @Test(.enabled(if: hasFFmpeg)) func readersOfEveryKindAtOnceFinish() async throws {
        let f = try SessionFixture(video: true), file = f.dir.appendingPathComponent("media/a.mp4"), store = f.store
        try store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0.5, out: 3)]
            return "cut"
        }
        let content = try SessionContent.load(project: store.load(), projectDir: f.dir)
        let watchdog = Watchdog(seconds: 200), cores = ProcessInfo.processInfo.activeProcessorCount
        defer { watchdog.stop() }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<3 * cores {
                group.addTask { #expect(await LinkedWaveform.decode(file).count > 1_000) }
            }
            for n in 0..<8 {
                group.addTask { try await MediaReverser.video(file, range: 0.5...3, to: f.dir.appendingPathComponent("back\(n).mov")) }
                group.addTask { try await MediaReverser.audio(file, range: 0.5...5, usable: 0...6, to: f.dir.appendingPathComponent("back\(n).wav")) }
                group.addTask { _ = try await MotionAnalyzer().analyze(url: file) }
                group.addTask { _ = try await LoudnessMeter.measure(file: file) }
                group.addTask { _ = try await StillFrame.image(content: content, atOutput: Double(n) / 4) }
                group.addTask { _ = try await AVAssetImageGenerator(asset: AVURLAsset(url: file)).image(at: CMTime(value: CMTimeValue(n), timescale: 2)) }
            }
            for n in 0..<2 {
                group.addTask {
                    _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: f.dir.appendingPathComponent("out\(n).mp4"), projectDir: f.dir)
                }
            }
            try await group.waitForAll()
        }
    }
}
