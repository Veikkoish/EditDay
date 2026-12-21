import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

/// `eday motion` group. The subcommands live in `MotionCommands.swift`; `spike` is the hidden Phase 6 harness.
struct MotionCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "motion", abstract: "Add and render motion graphics cutaways.",
        subcommands: [MotionTemplatesCommand.self, MotionAddCommand.self, MotionRenderCommand.self,
            MotionGCCommand.self, MotionSpikeCommand.self])
}

/// Renders one HTML page to HEVC with alpha and prints the spike gate numbers (one JSON line with --json).
struct MotionSpikeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "spike", abstract: "MotionRenderer spike harness (Phase 6 Task A).", shouldDisplay: false)
    @Option(help: "HTML page.") var page: String
    @Option(help: "Clip length in seconds.") var seconds: Double = 5
    @Option(help: "WxH in pixels.") var size: String = "1080x1920"
    @Option(help: "Frames per second.") var fps: Double = 30
    @Option(help: "Output .mov.") var out: String
    @Option(help: "Dump the first N pre-encode frames (≤ 10) as PNG next to --out in frames/.") var dumpFrames = 0
    @Option(help: "Transparency method: public, kvc or dual.") var method: String = "kvc"
    @Option(help: "Probe: none, barcode or alpha.") var probe: String = "none"
    @Option(help: "Real-time sleep between frames, ms (gate a5).") var sleepMs = 0
    @Option(help: "Write per-frame SHA-256 of the pre-encode BGRA to this file.") var hashes: String?
    @Option(help: "AVVideoQualityKey, 0–1.") var quality: Double = 0.9
    @Flag(help: "Read the clip back with AVAssetReader (b1–b4).") var readback = false
    @Option(help: "With --readback: max per-channel diff against this clip (b3).") var compare: String?
    @Flag(help: "Print one JSON line.") var json = false

    func run() async throws {
        let parts = size.lowercased().split(separator: "x").compactMap { Int($0) }
        guard parts.count == 2, let method = MotionSpike.Method(rawValue: method),
              let probe = MotionSpike.Probe(rawValue: probe)
        else { throw ValidationError("bad --size, --method or --probe") }
        let output = fileURL(out)
        let options = MotionSpike.Options(
            page: fileURL(page), output: output, width: parts[0], height: parts[1], fps: fps, seconds: seconds,
            method: method, probe: probe, sleepMilliseconds: sleepMs, dumpFrames: min(dumpFrames, 10),
            frameDirectory: output.deletingLastPathComponent().appendingPathComponent("frames"),
            hashesFile: hashes.map(fileURL), quality: quality, readback: readback, compareWith: compare.map(fileURL))
        let report = try await guarded { () throws(PipelineError) in try await MotionSpike.run(options) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = json ? [.sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .prettyPrinted]
        print(String(decoding: try encoder.encode(report), as: UTF8.self))
    }
}
