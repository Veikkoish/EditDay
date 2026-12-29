import EditDayCore
import EditDayGraphics
import Foundation
import Testing
@testable import EditDayPipeline

@Suite(.heavyMedia) struct TimelineSessionTests {
    private func open() async throws -> (TimelineE2EProject, ProjectSession) {
        let env = try TimelineE2EProject.make(ignoreEnvironment: true)
        return (env, try await ProjectSession.open(env.dir, watch: false))
    }

    @Test func splitAtTheFirstWordIsRefusedAndWritesNothing() async throws {
        let (env, session) = try await open()
        defer { withExtendedLifetime(env) {} }
        let state = await session.state()
        let card = try #require(state.content.inputs.detailed.cards.first)
        let first = try #require(card.firstWord)
        #expect(!ProjectSession.canSplit(card: 0, beforeWord: first, content: state.content))
        await #expect(throws: PipelineError.self) {
            _ = try await session.splitCaption(card: 0, beforeWord: first, wordsDigest: state.content.wordsDigest,
                                               expected: state.base)
        }
        #expect(await session.state().base == state.base)
    }

    @Test func splitClearsTheCardsOverride() async throws {
        let (env, session) = try await open()
        defer { withExtendedLifetime(env) {} }
        var content = await session.content
        let cards = content.inputs.detailed.cards
        let i = try #require(cards.indices.first { i in
            guard let f = cards[i].firstWord, let l = cards[i].lastWord, f < l else { return false }
            return ProjectSession.canSplit(card: i, beforeWord: f + 1, content: content)
        })
        try await session.setCaptionText(card: i, text: "custom", wordsDigest: content.wordsDigest,
                                         start: cards[i].start, end: cards[i].end)
        let state = await session.state()
        content = state.content
        let first = try #require(cards[i].firstWord)
        let saved = try await session.splitCaption(card: i, beforeWord: first + 1, wordsDigest: content.wordsDigest,
                                                   expected: state.base)
        #expect(saved.project.captions.overrides.isEmpty)
        #expect(saved.project.captions.boundaries.count == 1)
    }

    @Test func invalidMotionValuesAreRefused() async throws {
        let (env, session) = try await open()
        defer { withExtendedLifetime(env) {} }
        let base = await session.state().base
        let params: JSONValue = .object(["template": .string("counter"), "values": .object(["to": .string("many")])])
        await #expect(throws: PipelineError.self) {
            _ = try await session.setCutawayParams(id: env.motion, params: params, expected: base)
        }
        #expect(await session.state().base == base)
    }

    @Test func addingATextCardIsOneStrictVersion() async throws {
        let (env, session) = try await open()
        defer { withExtendedLifetime(env) {} }
        let before = await session.state()
        let preset = try #require(TextCardPreset.all.first { $0.name == "Lower third" })
        await #expect(throws: PipelineError.self) {
            _ = try await session.addTextCard(preset, text: "  ", at: 1, expected: before.base)
        }
        #expect(await session.state().base == before.base, "an empty text writes nothing")
        let (saved, id) = try await session.addTextCard(preset, text: "Veikko · host", at: 1, expected: before.base)
        #expect(saved.project.version == before.base.version + 1)
        #expect(saved.project.cutaways.count == before.content.inputs.project.cutaways.count + 1)
        let card = try #require(saved.project.cutaways.first { $0.id == id })
        #expect(card.kind == .motion && card.asset?.hasPrefix("assets/motion/") == true && card.manualRange != nil)
        #expect(card.params?["template"]?.stringValue == "text-card")
        #expect(card.params?["values"]?["text"]?.stringValue == "Veikko · host")
        #expect(card.params?["values"]?["position"]?.stringValue == "lower-third")
        // The same base is now stale: a second add on it is refused and writes nothing.
        await #expect(throws: PipelineError.self) {
            _ = try await session.addTextCard(preset, text: "again", at: 2, expected: before.base)
        }
        #expect(await session.state().base.version == before.base.version + 1)
    }

    @Test func textCardValuesAreValidated() throws {
        let directory = try #require(MotionRenderers.templatesDirectory)
        let schema = try #require(try MotionTemplates.schema(for: "text-card", in: directory))
        let good: JSONValue = .object(["text": .string("hi"), "size": .int(80), "position": .string("top"),
                                       "color": .string("#fff"), "box": .bool(true)])
        #expect(MotionTemplates.problems(good, schema: schema).isEmpty)
        for preset in TextCardPreset.all {
            let values = preset.params(text: preset.sample)["values"] ?? .null
            #expect(MotionTemplates.problems(values, schema: schema).isEmpty, "\(preset.name)")
        }
        for bad: JSONValue in [.object(["position": .string("middle")]), .object(["size": .string("big")]),
                               .object(["box": .string("yes")]), .object(["font": .string("arbitrary")]), .object(["extra": .int(1)])] {
            #expect(!MotionTemplates.problems(bad, schema: schema).isEmpty, "\(bad)")
        }
    }

    @Test func cutEdgeWithAnOldWordsDigestIsRefused() async throws {
        let (env, session) = try await open()
        defer { withExtendedLifetime(env) {} }
        let base = await session.state().base
        await #expect(throws: PipelineError.self) {
            _ = try await session.applyCutEdge(.remove(3...4), wordsDigest: "old", expected: base)
        }
    }

    @Test func motionCannotBeSwapped() async throws {
        let (env, session) = try await open()
        defer { withExtendedLifetime(env) {} }
        let base = await session.state().base
        await #expect(throws: PipelineError.self) {
            _ = try await session.swapCutawayAsset(id: env.motion, file: env.swapFile, expected: base)
        }
    }

    @Test func importAssetCopiesWithASidecar() throws {
        let env = try TimelineE2EProject.make(ignoreEnvironment: true)
        let asset = try CutawayEdit(paths: EditDayPaths()).importAsset(env.swapFile, kind: nil, projectDir: env.dir)
        #expect(asset.kind == "photo")
        let url = env.dir.appendingPathComponent(asset.relative)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(FileManager.default.fileExists(atPath: AssetSource.sidecarURL(for: url).path))
    }

    @Test func motionStatusIsStaleUntilTheHashFileExists() async throws {
        let (env, session) = try await open()
        defer { withExtendedLifetime(env) {} }
        let content = await session.content
        #expect(ProjectSession.motionStatus(content: content, projectDir: env.dir)[env.motion]?.stale == true)
        let c = try #require(content.inputs.project.cutaways.first { $0.id == env.motion })
        let piece = try MotionPieces.resolve(c, inputs: content.inputs, projectDir: env.dir,
                                             templates: MotionRenderers.templatesDirectory, backend: "webkit-1")
        let file = env.dir.appendingPathComponent(piece.asset)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: file)
        #expect(ProjectSession.motionStatus(content: content, projectDir: env.dir)[env.motion]?.stale == false)
        await session.reloadContent()
        #expect(await session.content.inputs.cutawayAssets[env.motion]?.lastPathComponent == file.lastPathComponent)
    }

    @Test func wholeCutoutFillsGapsAndKeepsExistingPlacement() async throws {
        let (env, session) = try await open()
        defer { withExtendedLifetime(env) {} }
        let state = await session.state()
        let end = Int((state.content.duration * 1000).rounded())
        var section = CompositionSection(startMs: end / 3, endMs: end * 2 / 3, mode: .video,
                                         centerX: 0.4, scale: 0.8, colorHex: "#224466")
        _ = try await session.applySection(section, expected: state.base)
        let result = try await session.cutoutWholeVideo(expected: await session.state().base)
        section.mode = .cutout
        #expect(result.project.compositionSections == [
            .init(startMs: 0, endMs: section.startMs, mode: .cutout),
            section, .init(startMs: section.endMs, endMs: end, mode: .cutout)
        ])
    }

    @Test func correctingAWordUpdatesMatchingOverrideAndPreservesCustomText() async throws {
        let (env, session) = try await open()
        defer { withExtendedLifetime(env) {} }
        let content = await session.content
        let card = try #require(content.inputs.detailed.cards.first)
        let index = try #require(card.firstWord)
        let old = content.transcript[index].text
        try await session.setCaptionText(card: 0, text: "Custom " + old, wordsDigest: content.wordsDigest,
                                         start: card.start, end: card.end)
        let state = await session.state()
        try await session.setWordText(index, text: "Zanzibar", wordsDigest: state.content.wordsDigest, expected: state.base)
        #expect(await session.content.captions.first { $0.card == 0 }?.text == "Custom Zanzibar")
    }

    @Test func overriddenCaptionReportsTheCurrentWordTextAsGenerated() async throws {
        let (env, session) = try await open()
        defer { withExtendedLifetime(env) {} }
        var content = await session.content
        let card = try #require(content.inputs.detailed.cards.first)
        let word = try #require(card.firstWord)
        try await session.setCaptionText(card: 0, text: "custom", wordsDigest: content.wordsDigest,
                                         start: card.start, end: card.end)
        var state = await session.state()
        try await session.setWordText(word, text: "Zanzibar", wordsDigest: state.content.wordsDigest, expected: state.base)
        state = await session.state()
        content = state.content
        let item = try #require(content.captions.first { $0.card == 0 })
        #expect(item.text == "custom")
        #expect(item.originalText.lowercased().contains("zanzibar"))
    }

    /// A trim gives every clip a fixed place. Words cut or restored afterwards must still move the clips along with
    /// the captions and overlays that follow them.
    @Test func cuttingWordsAfterATrimKeepsLaterClipsInSync() async throws {
        let f = try SessionFixture()
        try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 3, outputStart: 0), Cut(id: "c2", source: "a", in: 3, out: 6, outputStart: 3.5)]
            var c = Cutaway(id: "g", start: .t(0), end: .t(1), kind: .photo, asset: "p.png")
            c.manualRange = 4...5
            p.cutaways = [c]
            return "setup"
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let digest = await session.content.wordsDigest
        try await session.removeWords(1...2, wordsDigest: digest)
        let cut = await session.snapshot.project, map = TimelineMap(cuts: cut.cuts)
        let c2 = try #require(map.entries.last)
        let overlay = try #require(cut.cutaways.first?.manualRange)
        #expect(c2.cutID == "c2" && c2.outputStart < 3.4)
        // The overlay started over 3.5 s of the recording.
        #expect(abs(overlay.lowerBound - c2.output(atSource: 3.5)) < 1e-6)
        #expect(abs(c2.outputStart - map.entries[map.entries.count - 2].outputEnd - 0.5) < 1e-6)  // the gap stays
        try await session.restoreWords(1...2, wordsDigest: digest)
        let restored = await session.snapshot.project
        let again = try #require(TimelineMap(cuts: restored.cuts).entries.last)
        let back = try #require(restored.cutaways.first?.manualRange)
        #expect(again.outputStart > c2.outputStart && abs(back.lowerBound - again.output(atSource: 3.5)) < 1e-6)
    }
}
