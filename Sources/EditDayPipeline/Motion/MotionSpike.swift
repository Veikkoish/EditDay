import EditDayGraphics
import Foundation

/// Pipeline entry point for the hidden `eday motion spike` harness (Phase 6 Task A). `eday` depends only on Core and
/// Pipeline, so this re-exports the Graphics spike runner with Pipeline's error type.
public enum MotionSpike {
    public typealias Options = MotionSpikeOptions
    public typealias Report = MotionSpikeReport
    public typealias Method = TransparencyMethod
    public typealias Probe = SpikeProbe

    @MainActor
    public static func run(_ options: Options) async throws(PipelineError) -> Report {
        do {
            return try await MotionSpikeRunner.run(options)
        } catch {
            throw .user(error.description)
        }
    }
}
