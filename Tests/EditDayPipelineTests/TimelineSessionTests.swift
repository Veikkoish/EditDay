import EditDayCore
import EditDayGraphics
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct TimelineSessionTests {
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
}
