import EditDayCore
import EditDayEval
import Foundation
import Testing
@testable import EditDayPipeline

@Suite(.heavyMedia) struct MotionEvalTests {
    func makeReference(_ f: SessionFixture) throws -> URL {
        let dir = f.sb.root.appendingPathComponent("ref", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cards = #"[{"text":"hello there friend","start":0,"end":3},{"text":"second part here now","start":3,"end":7}]"#
        try Data(cards.utf8).write(to: dir.appendingPathComponent("captions.ref.json"))
        return dir
    }

    @Test func cutawayRefOverridesTheReferenceFolder() async throws {
        let f = try SessionFixture()
        let ref = try makeReference(f)
        let runs = f.sb.root.appendingPathComponent("runs.ref.json")
        try Data(#"{"duration":7,"fps":30,"minDuration":0.5,"note":"x","runs":[{"start":3,"end":7,"label":"M1"}]}"#.utf8).write(to: runs)
        var notes: [String] = []
        let report = await Eval(paths: f.sb.paths).cutawayTimingReport(
            project: try f.store.load(), reference: ref, projectDir: f.dir, cutawayRef: runs, notes: &notes)
        #expect(report?.refRuns == 1 && report?.mappedRuns == 1)
        let none = await Eval(paths: f.sb.paths).cutawayTimingReport(
            project: try f.store.load(), reference: ref, projectDir: f.dir, notes: &notes)
        #expect(none == nil)
    }

    @Test func computedRunsAreNeverWrittenIntoTheReferenceFolder() async throws {
        let f = try SessionFixture(video: true)
        let ref = try makeReference(f)
        let fm = FileManager.default
        try fm.copyItem(at: f.dir.appendingPathComponent("media/a.mp4"), to: ref.appendingPathComponent("edit.mov"))
        let before = try fm.contentsOfDirectory(atPath: ref.path).sorted()
        var notes: [String] = []
        _ = await Eval(paths: f.sb.paths).cutawayTimingReport(
            project: try f.store.load(), reference: ref, projectDir: f.dir, notes: &notes)
        #expect(try fm.contentsOfDirectory(atPath: ref.path).sorted() == before)
        #expect(fm.fileExists(atPath: f.dir.appendingPathComponent("eval/cutaways.ref.json").path), "\(notes)")
    }
}
