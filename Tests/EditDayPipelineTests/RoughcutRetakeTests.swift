import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// Talking-head journey: a false start followed by a clean repeat is cut automatically.
@Suite struct RoughcutRetakeTests {
    @Test(.enabled(if: hasFFmpeg)) func falseStartIsDroppedAndLastTakeKept() async throws {
        let sb = try Sandbox()
        let dir = URL(fileURLWithPath: try sb.makeProject().path)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: try #require(ffmpegPath))
        p.arguments = ["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=30:duration=6",
                       "-f", "lavfi", "-i", "sine=frequency=440:duration=6", "-shortest", "-pix_fmt", "yuv420p",
                       "-c:a", "aac", dir.appendingPathComponent("media/a.mp4").path]
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        let store = ProjectStore(directory: dir)
        try store.mutate(command: "test-source") { project in
            project.sources.append(Source(id: "a", mediaId: "sha256:x", path: "media/a.mp4", role: .talent, duration: 6))
            return "source"
        }
        let first = ["today", "I", "want", "to", "show", "you"]
        let second = ["today", "I", "want", "to", "show", "you", "the", "new", "editor"]
        var words: [Word] = []
        for (i, w) in first.enumerated() { words.append(Word(text: w, start: 0.5 + Double(i) * 0.3, end: 0.5 + Double(i) * 0.3 + 0.25)) }
        for (i, w) in second.enumerated() { words.append(Word(text: w, start: 3.0 + Double(i) * 0.3, end: 3.0 + Double(i) * 0.3 + 0.25)) }
        try TranscriptFiles.write(WordTranscript(engine: "fake", source: "a", words: words),
                                  to: dir.appendingPathComponent(TranscriptFiles.wordsFile))

        let summary = try await PlanRoughcut(paths: sb.paths).run(projectDir: dir)
        #expect(summary.retakes >= 1)
        #expect(summary.retakeTexts.first?.contains("today I want") == true)
        let cuts = try store.load().cuts
        #expect(!cuts.contains { $0.in <= 1.0 && $0.out >= 1.8 }, "the first attempt must not be kept")
        #expect(cuts.contains { $0.in <= 3.0 && $0.out >= 5.5 }, "the final take must be kept")
        #expect(summary.removedSeconds > 2)  // a retake at the very start is counted as "head" (see RoughcutTests)
    }
}
