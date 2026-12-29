import EditDayCore
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

/// One at a time: every render encodes a clip, and many encoders at once starve the timing tests of other suites.
@Suite(.heavyMedia, .serialized) struct BlenderRunTests {
    private func run(_ b: BlenderFixture, _ quality: String, _ change: (inout BlenderShots.RunRequest) -> Void = { _ in }) async throws -> BlenderRunSummary {
        var request = BlenderShots.RunRequest(quality: quality)
        change(&request)
        return try await b.shots.run(request)
    }

    private func edit(_ b: BlenderFixture, _ body: @escaping (inout Project) -> Void) throws {
        try b.f.store.mutate(command: "other") { p in
            body(&p)
            return "other"
        }
    }

    /// A 4 s draft shown from 1 s into the shot, for 1.5 s.
    private func trimmed() async throws -> BlenderFixture {
        let b = try BlenderFixture()
        _ = try await b.shots.add(b.request(.time(1, seconds: 4)))
        try edit(b) { p in
            p.cutaways[0].manualRange = 2...3.5
            p.cutaways[0].mediaOffset = 1
        }
        return b
    }

    @Test func aRunRendersTheUsedPartAndShowsTheSameMoments() async throws {
        let b = try await trimmed()
        let result = try await run(b, "medium"), project = try b.project()
        let source = try #require(project.sources.last), recipe = try #require(source.blender), clip = try #require(project.cutaways.last)
        #expect(result.started && result.replaced == [source.id] && result.failed.isEmpty)
        // 1…2.5 s of the shot, with half a second on each side.
        #expect(abs(recipe.start - 0.5) < 0.001 && abs(recipe.end - 3) < 0.001 && abs(source.duration - 2.5) < 0.04)
        #expect(recipe.quality == "medium" && recipe.step == 1 && clip.asset == source.path && clip.manualRange == 2...3.5)
        #expect(abs((clip.params?["in"]?.doubleValue ?? 0) + clip.mediaOffset - 0.5) < 0.001)
        // Nothing changed: nothing to do. A final is still better than a medium.
        let drawn = b.blender.drawn
        let again = try await run(b, "medium")
        #expect(again.skipped == [source.id] && b.blender.drawn == drawn)
        #expect(try await run(b, "final").replaced == [source.id])
        #expect(try b.project().sources.last?.display == PixelSize(width: 320, height: 568))
        #expect(try await run(b, "medium").skipped == [source.id])
    }

    @Test func aFinalOverTheBudgetSaysSoAndRendersNothing() async throws {
        let b = try await trimmed()
        b.blender.speed.withLock { $0 = { Double($0) / 8 } }  // 16 samples: 2 s a frame
        let before = try b.project()
        let result = try await run(b, "final") { $0.budget = 60 }
        #expect(!result.started && abs(result.estimate - 151) < 3 && result.lines.contains { $0.contains("--budget 3") && $0.contains("--samples 8") })
        #expect(try b.project().version == before.version)
        #expect(try await run(b, "final") { $0.budget = 100; $0.samples = 8 }.started)
        #expect(try b.project().sources.last?.blender?.samples == 8)
    }

    @Test func aMediumTakesTheBestSettingThatFits() async throws {
        for (budget, samples, step) in [(100.0, 8, 1), (50.0, 4, 1), (20.0, 4, 2)] {
            let b = try await trimmed()
            b.blender.speed.withLock { $0 = { Double($0) / 8 } }  // 75 frames: 75 s, 37 s, 19 s
            #expect(try await run(b, "medium") { $0.budget = budget }.started)
            let recipe = try #require(try b.project().sources.last?.blender)
            #expect(recipe.samples == samples && recipe.step == step)
        }
    }

    @Test func renderingAgainKeepsWhatTheRunChose() async throws {
        let b = try await trimmed()
        b.blender.speed.withLock { $0 = { Double($0) / 8 } }
        _ = try await run(b, "medium") { $0.budget = 50 }  // 4 samples, frames 15–90 of 120
        let before = try b.project(), id = try #require(before.sources.last?.id), renders = b.blender.calls(.shot).count
        let same = try await b.shots.render(.init(id: id))
        #expect(same.lines[0].contains("nothing changed") && b.blender.calls(.shot).count == renders)
        #expect(try b.project().version == before.version)
        try Data("model v2, longer".utf8).write(to: b.model)
        _ = try await b.shots.render(.init(id: id))
        let old = try #require(before.sources.last?.blender), new = try #require(try b.project().sources.last?.blender)
        #expect(new.hash != old.hash && new.samples == 4 && new.step == old.step && new.start == old.start && new.end == old.end)
    }

    @Test func editsDuringAFinalSurviveTheSwapAndUndoReturnsTheDraft() async throws {
        let b = try await trimmed(), store = b.f.store, once = Mutex(false)
        let draft = try #require(try b.project().sources.last)
        b.blender.during.withLock {
            $0 = {
                // Not while measuring: in the middle of the real render.
                guard b.blender.calls(.shot).last?.job["step"] == .int(1), b.blender.calls(.shot).last?.job["samples"] == .int(16),
                      once.withLock({ done in defer { done = true }; return !done }) else { return }
                _ = try? store.mutate(command: "other") { p in
                    p.cutaways[0].manualRange = 3...5.5  // moved, and longer than the spare half second
                    p.cutaways[0].mediaOffset = 0.8
                    p.cutaways[0].lane = 1
                    p.cutaways[0].highlights = [PictureHighlight(id: "h1", shape: .ellipse, rect: NormalizedRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), start: 0.9)]
                    return "other"
                }
            }
        }
        let result = try await run(b, "final")
        #expect(result.replaced == [draft.id] && once.withLock { $0 })
        let after = try b.project(), clip = try #require(after.cutaways.last), recipe = try #require(after.sources.last?.blender)
        #expect(recipe.quality == "final" && clip.manualRange == 3...5.5 && clip.lane == 1)
        #expect(abs((clip.params?["in"]?.doubleValue ?? 0) + clip.mediaOffset + recipe.start - 0.8) < 0.001 && recipe.end >= 3.3)
        let mark = try #require(clip.highlights?.first)
        #expect(abs(mark.start + (clip.params?["in"]?.doubleValue ?? 0) + recipe.start - 0.9) < 0.001)

        let undone = try HistoryService(projectDir: b.f.dir).undo().project
        #expect(undone.sources.last == draft && undone.cutaways.last?.asset == draft.path && undone.cutaways.last?.manualRange == 3...5.5)
        #expect(FileManager.default.fileExists(atPath: b.f.dir.appendingPathComponent(draft.path).path))
    }

    @Test func aClipDeletedMeanwhileOnlyUpdatesTheLibrary() async throws {
        let b = try await trimmed(), store = b.f.store
        b.blender.during.withLock { $0 = { _ = try? store.mutate(command: "other") { p in p.cutaways = []; return "other" } } }
        _ = try await run(b, "final")
        let project = try b.project()
        #expect(project.cutaways.isEmpty && project.sources.last?.blender?.quality == "final")
    }

    @Test func switchingProjectsNeverMovesARender() async throws {
        let b = try await trimmed(), other = try SessionFixture()
        let untouched = try Data(contentsOf: other.dir.appendingPathComponent("project.json"))
        let paths = b.f.sb.paths, dir = other.dir
        b.blender.during.withLock { $0 = { try? ProjectLibrary.setActive(dir, paths: paths) } }
        _ = try await run(b, "medium")
        #expect(try b.project().sources.last?.blender?.quality == "medium")
        #expect(try Data(contentsOf: other.dir.appendingPathComponent("project.json")) == untouched)
        #expect(!FileManager.default.fileExists(atPath: other.dir.appendingPathComponent(BlenderShots.folder).path))
    }

    @Test func aRunIsOnTheBoardAndCanBeCancelledFromThere() async throws {
        let b = try await trimmed(), board = b.shots.jobs, seen = Mutex<[BlenderJob]>([]), before = try b.project()
        b.blender.during.withLock {
            $0 = {
                let jobs = board.running()
                seen.withLock { $0 += jobs }
                for job in jobs { board.cancel(job.id) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        b.blender.stop(after: 1)
        await #expect(throws: PipelineError.self) { try await run(b, "final") }
        let job = try #require(seen.withLock { $0.first })
        #expect(job.title == "Blender final run" && job.pid == getpid() && job.project == b.f.dir.path)
        let after = try b.project()
        #expect(board.running().isEmpty && after == before)
    }

    @Test func aCrashedJobLeavesTheBoard() throws {
        let b = try BlenderFixture(), board = b.shots.jobs
        let job = BlenderJob(id: "x", pid: getpid(), project: "p", title: "t", step: "s", fraction: 0, started: Date())
        board.write(job)
        #expect(board.running().map(\.id) == ["x"])
        #expect(board.running(now: Date().addingTimeInterval(120)).isEmpty && board.running().isEmpty)
    }

    @Test func gcKeepsWhatTheProjectItsHistoryAndReversedCopiesNeed() async throws {
        let b = try BlenderFixture(), fm = FileManager.default, old = Date().addingTimeInterval(-3600)
        _ = try await b.shots.add(b.request(.time(1, seconds: 1)))
        let draft = try #require(try b.project().sources.last?.path)
        _ = try await run(b, "medium")  // the draft is only in the history now
        let now = try #require(try b.project().sources.last?.path)
        let media = b.f.dir.appendingPathComponent(BlenderShots.folder), reversed = b.f.dir.appendingPathComponent(ReverseClip.folder)
        for name in ["stray-0123456789ab.mov", "turned-0123456789ab.mov"] { try Data("x".utf8).write(to: media.appendingPathComponent(name)) }
        try fm.createDirectory(at: reversed, withIntermediateDirectories: true)
        try JSONEncoder().encode(ReversedMedia(original: "\(BlenderShots.folder)/turned-0123456789ab.mov", start: 0, end: 1))
            .write(to: reversed.appendingPathComponent("r.mov.reversed.json"))
        let model = b.f.dir.appendingPathComponent("blender/stray.blend")
        try fm.createDirectory(at: model.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: model)
        for name in try fm.contentsOfDirectory(atPath: media.path) { try fm.setAttributes([.modificationDate: old], ofItemAtPath: media.appendingPathComponent(name).path) }
        #expect(try BlenderGC.gc(projectDir: b.f.dir, dryRun: true).removed == ["media/blender/stray-0123456789ab.mov"])
        _ = try BlenderGC.gc(projectDir: b.f.dir, dryRun: false)
        let left = Set(try fm.contentsOfDirectory(atPath: media.path).map { "\(BlenderShots.folder)/" + $0 })
        #expect(left == [draft, now, "\(BlenderShots.folder)/turned-0123456789ab.mov"] && fm.fileExists(atPath: model.path))
        // Twenty versions later nobody can undo to the draft.
        for n in 0..<21 { try edit(b) { $0.title = "t\(n)" } }
        #expect(try BlenderGC.gc(projectDir: b.f.dir, dryRun: false).removed == [draft])
    }

    @Test func aClipWhoseModelIsGoneDoesNotStopTheOthers() async throws {
        let b = try await trimmed(), other = b.model.deletingLastPathComponent().appendingPathComponent("desk.blend")
        try Data("desk".utf8).write(to: other)
        let gone = try await b.shots.add(.init(file: other.path, placement: .time(4, seconds: 1)))
        try FileManager.default.removeItem(at: other)
        let result = try await run(b, "final")
        #expect(result.failed == [gone.source] && result.replaced.count == 1)
        #expect(result.lines.contains { $0.contains("failed: \(gone.source)") && $0.contains("the model is gone") })
    }

    @Test func aLoopingClipIsNotRunTwice() async throws {
        let b = try BlenderFixture()
        let made = try await b.shots.add(b.request(.time(0, seconds: 1)))
        try edit(b) { $0.cutaways[0].manualRange = 0...3 }
        #expect(try await run(b, "medium").replaced == [made.source])
        let version = try b.project().version
        #expect(try await run(b, "medium").skipped == [made.source])
        #expect(try b.project().version == version)
    }

    @Test func aProjectRenamedMeanwhileLeavesNoFolderBehind() async throws {
        let b = try await trimmed(), dir = b.f.dir, moved = dir.deletingLastPathComponent().appendingPathComponent("renamed")
        b.blender.during.withLock { $0 = { try? FileManager.default.moveItem(at: dir, to: moved) } }
        let error = await #expect(throws: PipelineError.self) { try await b.shots.render({ var r = BlenderShots.RenderRequest(id: "c1"); r.quality = "medium"; return r }()) }
        #expect(error?.message.contains("moved or renamed") == true && !FileManager.default.fileExists(atPath: dir.path))
    }
}
