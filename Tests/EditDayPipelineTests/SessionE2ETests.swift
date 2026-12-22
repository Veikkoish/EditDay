import Darwin
import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// The built `eday` executable in the products dir of the test image that is running (e.g. `.build-t1/debug/eday`),
/// found via `dladdr` on this image, or `$EDITDAY_CLI`. Nil if absent (the tests then fail, not skip).
func builtEday() -> URL? {
    var info = Dl_info()
    if dladdr(#dsohandle, &info) != 0, let name = info.dli_fname {
        var dir = URL(fileURLWithPath: String(cString: name))
        while dir.path != "/" && dir.pathExtension != "xctest" { dir.deleteLastPathComponent() }
        let eday = dir.deletingLastPathComponent().appendingPathComponent("eday")
        if dir.pathExtension == "xctest", FileManager.default.isExecutableFile(atPath: eday.path) { return eday }
    }
    let explicit = ProcessInfo.processInfo.environment["EDITDAY_CLI"].map { URL(fileURLWithPath: $0) }
    if let explicit, FileManager.default.isExecutableFile(atPath: explicit.path) { return explicit }
    return nil
}

/// Runs `eday` in another process; returns (exit status, stderr, the instant it exited).
func runEday(_ eday: URL, _ args: [String], home: URL) async throws -> (Int32, String, ContinuousClock.Instant) {
    let p = Process()
    p.executableURL = eday
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["EDITDAY_HOME"] = home.path
    p.environment = env
    // Never use an undrained Pipe here: a child that writes more than the 64 KB pipe buffer blocks forever and the
    // termination handler never fires (the `swift test` hang). stderr goes to a file; stdout is discarded.
    let errURL = FileManager.default.temporaryDirectory.appendingPathComponent("runeday-\(UUID().uuidString).err")
    FileManager.default.createFile(atPath: errURL.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: errURL) }
    let err = try FileHandle(forWritingTo: errURL)
    defer { try? err.close() }
    p.standardError = err
    p.standardOutput = FileHandle.nullDevice
    let exited: ContinuousClock.Instant = await withCheckedContinuation { c in
        p.terminationHandler = { _ in c.resume(returning: ContinuousClock.now) }
        do { try p.run() } catch { c.resume(returning: ContinuousClock.now); return }
        // Safety guard: a wedged child must fail the test, not hang the whole run.
        DispatchQueue.global().asyncAfter(deadline: .now() + 120) { if p.isRunning { p.terminate() } }
    }
    let stderr = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
    return (p.terminationStatus, stderr, exited)
}

/// End-to-end: the session the app uses, driven against a real project folder while the built `eday` mutates it
/// from another process.
@Suite(.serialized) struct SessionE2ETests {
    @Test func externalEdayMutationThenManualCutUndoRedo() async throws {
        guard let eday = builtEday() else {
            Issue.record("built eday executable not found next to the test bundle; run swift build first")
            return
        }
        let fx = try SessionFixture()
        let session = try await ProjectSession.open(fx.dir)
        defer { Task { await session.close() } }
        let log = await EventLog(session)
        let v0 = await session.snapshot.version
        #expect(await session.content.transcript.allSatisfy(\.kept))  // uncut: the whole source

        // 1. External mutation: `eday roughcut` in another process (ProjectStore.mutate + activity line).
        let (status, stderr, exited) = try await runEday(eday, ["roughcut", "--project", fx.dir.path], home: fx.sb.paths.home)
        #expect(status == 0, "eday roughcut failed: \(stderr)")
        let changed = await log.waitFor(timeout: .seconds(15)) {
            if case .projectChanged(_, let new, _) = $0 { return new.version == v0 + 1 }
            return false
        }
        let seenActivity = await log.waitFor(timeout: .seconds(15)) { event in
            switch event {
            case .activityAppended(let a): return a.contains { $0.command == "roughcut" && $0.version == v0 + 1 }
            case .projectChanged(_, _, let a): return a.contains { $0.command == "roughcut" && $0.version == v0 + 1 }
            default: return false
            }
        }
        let changedAt = try #require(changed, "watcher did not report eday's write")
        let activityAt = try #require(seenActivity, "activity entry for roughcut not surfaced")
        #expect(changedAt - exited < .seconds(15), "project change surfaced after \(changedAt - exited)")
        #expect(activityAt - exited < .seconds(15), "activity surfaced after \(activityAt - exited)")
        let change = try #require(await log.projectChanges().first { $0.new.version == v0 + 1 })
        #expect(change.old.version == v0 && change.old.project.cuts.isEmpty)
        let roughcut = change.new.project
        #expect(roughcut.cuts.count >= 2)
        #expect(await session.activity.last?.command == "roughcut")
        #expect(await session.content.transcript.allSatisfy(\.kept))  // roughcut keeps every word
        print("SessionE2E: \(eday.path) roughcut surfaced \(changedAt - exited) after exit, activity after \(activityAt - exited)")

        // 2. Manual cut through the session → a new version with command "cut".
        let cut = try await session.removeWords(1...2)
        #expect(cut.version == v0 + 2)
        #expect(try fx.store.activity().last?.command == "cut")
        let kept = await session.content.transcript.map(\.kept)
        #expect(kept == [true, false, false, true, true, true, true])
        #expect(await session.historyState.undoTarget == v0 + 1)

        // 3. Undo restores the roughcut version's content as a new version.
        let undone = try await session.undo()
        #expect(undone.version == v0 + 3)
        #expect(undone.project.sameContent(as: roughcut))
        #expect(try fx.store.load().sameContent(as: roughcut))
        #expect(await session.content.transcript.allSatisfy(\.kept))
        #expect(await session.historyState.redoTarget == v0 + 2)

        // 4. Redo re-applies the cut.
        let redone = try await session.redo()
        #expect(redone.version == v0 + 4)
        #expect(redone.project.sameContent(as: cut.project))
        #expect(await session.content.transcript.map(\.kept) == kept)
        #expect(await session.historyState.redoTarget == nil)
        let commands = try HistoryService(projectDir: fx.dir).list(limit: 4).map(\.command)
        #expect(commands == ["redo", "undo", "cut", "roughcut"])
        await log.stop()
    }

    @Test func undoAfterExternalEditUndoesTheExternalEdit() async throws {
        guard let eday = builtEday() else {
            Issue.record("built eday executable not found next to the test bundle")
            return
        }
        let fx = try SessionFixture()
        let session = try await ProjectSession.open(fx.dir)
        defer { Task { await session.close() } }
        let log = await EventLog(session)
        let manual = try await session.removeWords(6...6)
        let (status, stderr, _) = try await runEday(eday, ["roughcut", "--project", fx.dir.path], home: fx.sb.paths.home)
        #expect(status == 0, "\(stderr)")
        _ = await log.waitFor(timeout: .seconds(15)) {
            if case .projectChanged(_, let new, _) = $0 { return new.version == manual.version + 1 }
            return false
        }
        #expect(await session.snapshot.version == manual.version + 1)
        let undone = try await session.undo()
        #expect(undone.project.sameContent(as: manual.project))  // undid eday's roughcut, back to the manual cut
        await log.stop()
    }
}
