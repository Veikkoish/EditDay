import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// `setCaptionStyle`: strict on version + digest, one history version, validated before anything is written.
@Suite struct CaptionStyleTests {
    let f: SessionFixture
    init() throws { f = try SessionFixture() }

    @Test func presetThenOverridesAreOneVersion() async throws {
        let s = try await ProjectSession.open(f.dir, watch: false)
        let base = EditBase(await s.snapshot)
        _ = try await s.setCaptionStyle(CaptionStyleEdit(preset: "bold-box", size: 0.05, color: "#FFE600", box: true),
                                        base: base, isInstalled: { _ in true })
        let p = try f.store.load()
        #expect(try f.store.loadSnapshot().version == base.version + 1)
        #expect(p.style == "bold-box" && p.captions.size == 0.05 && p.captions.color == "#FFE600" && p.captions.box == true)
        // A later preset resets earlier overrides.
        let again = EditBase(await s.snapshot)
        _ = try await s.setCaptionStyle(CaptionStyleEdit(preset: "outline"), base: again)
        let q = try f.store.load()
        #expect(q.style == "outline" && q.captions.size == nil && q.captions.color == nil && q.captions.box == nil)
    }

    @Test func staleBaseIsRefusedAndWritesNothing() async throws {
        let s = try await ProjectSession.open(f.dir, watch: false)
        let base = EditBase(await s.snapshot)
        try f.store.mutate(command: "eday") { p in p.title = "by eday"; return "eday" }
        let before = try f.store.loadSnapshot()
        do {
            _ = try await s.setCaptionStyle(CaptionStyleEdit(size: 0.06), base: base)
            Issue.record("expected staleEdit")
        } catch let error as PipelineError {
            #expect(error == ProjectSession.staleEdit)
        }
        let after = try f.store.loadSnapshot()
        #expect(after.digest == before.digest && after.project.captions.size == nil)
    }

    @Test func unknownFontPresetAndColorAreRefused() async throws {
        let s = try await ProjectSession.open(f.dir, watch: false)
        let base = EditBase(await s.snapshot)
        let before = try f.store.loadSnapshot().digest
        await expectThrows(.unknownFont("Nope Sans"), s, CaptionStyleEdit(font: "Nope Sans"), base, { $0 == "Helvetica Neue" })
        await expectThrows(.graphics(.styleNotFound("nope")), s, CaptionStyleEdit(preset: "nope"), base, { _ in true })
        await expectThrows(.user("\"red\" is not a color (use #RRGGBB)."), s, CaptionStyleEdit(color: "red"), base, { _ in true })
        #expect(try f.store.loadSnapshot().digest == before)
        _ = try await s.setCaptionStyle(CaptionStyleEdit(font: "Helvetica Neue"), base: base, isInstalled: { $0 == "Helvetica Neue" })
        #expect(try f.store.load().captions.font == "Helvetica Neue")
    }

    private func expectThrows(_ expected: PipelineError, _ s: ProjectSession, _ edit: CaptionStyleEdit, _ base: EditBase,
                              _ check: @escaping @Sendable (String) -> Bool) async {
        do {
            _ = try await s.setCaptionStyle(edit, base: base, isInstalled: check)
            Issue.record("expected \(expected)")
        } catch let error as PipelineError {
            #expect(error == expected)
        } catch { Issue.record("\(error)") }
    }
}
