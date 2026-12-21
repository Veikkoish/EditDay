import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// `edit(expected:)` (D3): version + digest checked after a refresh, never rebased.
@Suite struct StrictEditTests {
    let f: SessionFixture
    init() throws { f = try SessionFixture() }

    func strictCut(_ s: ProjectSession, base: EditBase) async throws -> ProjectSnapshot {
        try await s.edit(command: "cut", expected: base) { p, _ in
            p.cuts = [Cut(id: "x", source: "a", in: 0, out: 2)]
            return "strict cut"
        }
    }

    func expectStale(_ s: ProjectSession, base: EditBase) async {
        do {
            _ = try await strictCut(s, base: base)
            Issue.record("expected staleEdit")
        } catch let error as PipelineError {
            #expect(error == ProjectSession.staleEdit)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func savesOneVersionWhenNothingChanged() async throws {
        let s = try await ProjectSession.open(f.dir, watch: false)
        let base = EditBase(await s.snapshot)
        let saved = try await strictCut(s, base: base)
        let cut = try f.store.load().cuts.first?.id
        #expect(saved.version == base.version + 1 && cut == "x")
    }

    @Test func staleAfterAnExternalSave() async throws {
        let s = try await ProjectSession.open(f.dir, watch: false)
        let base = EditBase(await s.snapshot)
        try f.store.mutate(command: "eday") { p in p.title = "by eday"; return "eday" }
        let before = try f.store.loadSnapshot()
        await expectStale(s, base: base)
        let after = try f.store.loadSnapshot()
        #expect(after.digest == before.digest && after.project.cuts.isEmpty)  // no rebase: untouched
    }

    @Test func staleAfterAHandEditThatKeepsTheVersion() async throws {
        let s = try await ProjectSession.open(f.dir, watch: false)
        let base = EditBase(await s.snapshot)
        let url = f.store.projectFile
        var bytes = try Data(contentsOf: url)
        bytes.append(contentsOf: Array("\n\n".utf8))  // a hand save that keeps the version
        try bytes.write(to: url)
        let hand = try f.store.loadSnapshot()
        #expect(hand.version == base.version && hand.digest != base.digest)
        await expectStale(s, base: base)
        #expect(try f.store.loadSnapshot().digest == hand.digest)
    }

    @Test func staleAfterARevert() async throws {
        let s = try await ProjectSession.open(f.dir, watch: false)
        try f.store.mutate(command: "eday") { p in p.title = "one"; return "eday" }
        await s.reload()
        let base = EditBase(await s.snapshot)
        _ = try HistoryService(projectDir: f.dir).revert(to: base.version - 1)
        let reverted = try f.store.loadSnapshot()
        await expectStale(s, base: base)
        #expect(try f.store.loadSnapshot().digest == reverted.digest)
    }

    @Test func nonStrictEditsStillRebaseOnce() async throws {
        let s = try await ProjectSession.open(f.dir, watch: false)
        try f.store.mutate(command: "eday") { p in p.title = "by eday"; return "eday" }
        _ = try await s.removeWords(0...0)
        let p = try f.store.load()
        #expect(p.title == "by eday" && !p.cuts.isEmpty)
    }
}
