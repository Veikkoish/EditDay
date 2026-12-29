import EditDayCore
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

/// Collects progress values from any thread.
final class ProgressLog<Value: Sendable>: Sendable {
    private let seen = Mutex<[Value]>([])
    var values: [Value] { seen.withLock { $0 } }
    func add(_ value: Value) { seen.withLock { $0.append(value) } }
}

@Suite(.heavyMedia) struct WorkProgressTests {
    @Test(.enabled(if: hasFFmpeg)) func reversingCountsUpAcrossClips() async throws {
        let f = try SessionFixture(video: true)
        try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 1), Cut(id: "c2", source: "a", in: 3, out: 6)]
            return "setup"
        }
        let session = try await ProjectSession.open(f.dir)
        let log = ProgressLog<Double>()
        try await session.reverseClips([.picture("c1"), .picture("c2")]) { log.add($0) }
        #expect(log.values.count > 60)
        #expect(log.values == log.values.sorted() && log.values.last == 1)
        // The first clip is a quarter of the footage.
        #expect(log.values.contains { $0 > 0.1 && $0 < 0.25 })
    }

    @Test(.enabled(if: hasFFmpeg)) func importReportsReadingThenCopying() async throws {
        let f = try SessionFixture(video: true)
        let log = ProgressLog<(IngestStep, Double)>()
        let file = f.dir.appendingPathComponent("media/a.mp4")
        _ = try await Ingest(paths: f.sb.paths).run(files: [file], copy: true, projectDir: f.dir) { log.add(($0, $1)) }
        #expect(log.values.map(\.0).first == .reading && log.values.map(\.0).last == .copying)
        #expect(log.values.last { $0.0 == .reading }?.1 == 1 && log.values.last?.1 == 1)
    }
}
