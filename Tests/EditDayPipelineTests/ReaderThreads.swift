@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import EditDayMedia

/// Threads for test code that waits inside AVFoundation (`copyNextSampleBuffer`). With as many such waits on Swift's own threads as
/// the Mac has cores, the system gets no thread to deliver the samples on, and nothing in the process moves again:
/// `withTaskExecutorPreference(ReaderThreads.shared) { … }`.
final class ReaderThreads: TaskExecutor {
    static let shared = ReaderThreads()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "editday.tests.readers"
        queue.qualityOfService = .userInitiated
        // The system hands out 64 threads to all queues together, and reading needs some of them.
        queue.maxConcurrentOperationCount = 6
        return queue
    }()

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.addOperation { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}

/// What a player item plays, through the mix the player gets.
enum PlayedSound {
    static func read(_ asset: AVAsset, _ mix: AVAudioMix?, seconds: Double) async throws -> [Float] {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: AudioPass.pcmSettings(channels: 1))
        output.audioMix = mix
        reader.add(output)
        #expect(reader.startReading())
        return await withTaskExecutorPreference(ReaderThreads.shared) {
            var out: [Float] = []
            while let buffer = output.copyNextSampleBuffer() {
                guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
                var part = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
                let bytes = part.count * 4
                #expect(part.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) } == noErr)
                out += part
            }
            return Array(out.prefix(Int(seconds * 48_000)))
        }
    }
}
