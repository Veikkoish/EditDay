import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct CompositionSectionTests {
    @Test func validate() {
        for bad in [CompositionSection(startMs: -1, endMs: 1, mode: .video),
                    .init(startMs: 1, endMs: 1, mode: .video),
                    .init(startMs: 0, endMs: 11, mode: .video),
                    .init(startMs: 0, endMs: 1, mode: .video, centerX: .nan),
                    .init(startMs: 0, endMs: 1, mode: .video, scale: .infinity),
                    .init(startMs: 0, endMs: 1, mode: .video, scale: 0),
                    .init(startMs: 0, endMs: 1, mode: .video, colorHex: "#GGGGGG"),
                    .init(startMs: 0, endMs: 1, mode: .hidden, graphicsBehind: true)] {
            #expect(!bad.isValid(durationMs: 10))
        }
    }

    @Test func lifecycle() async throws {
        let fixture = try SessionFixture()
        let session = try await ProjectSession.open(fixture.dir, watch: false)
        let initial = await session.state().base
        #expect(try fixture.store.load().compositionSections == nil)
        let legacy = await session.content.timeline
        let full = CompositionSection(startMs: 0, endMs: 6000, mode: .hidden)
        let saved = try await session.applySection(full, expected: initial)
        let middle = CompositionSection(startMs: 500, endMs: 2000, mode: .cutout, graphicsBehind: true)
        await #expect(throws: ProjectSession.staleEdit) {
            try await session.applySection(middle, expected: initial)
        }
        let split = try await session.applySection(middle, expected: EditBase(saved))
        let reopened = try await ProjectSession.open(fixture.dir, watch: false)
        let timeline = await reopened.content.timeline
        #expect(timeline.compositionSections.count == 3)
        #expect(timeline.compositionSection(atMs: 500) == middle)
        #expect(timeline.compositionSection(atMs: 2000)?.mode == .hidden)
        #expect(timeline.compositionSection(atMs: 6000) == nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(timeline) != encoder.encode(legacy))
        try await session.clearSection(startMs: 500, endMs: 2000, expected: EditBase(split))
        #expect(await session.content.timeline.compositionSection(atMs: 500) == nil)
        _ = try await session.undo()
        #expect(await session.content.timeline == timeline)
        _ = try await session.redo()
        #expect(await session.content.timeline.compositionSection(atMs: 500) == nil)
    }

    /// The layouts of a video whose every word was cut came back over whatever was put on the timeline next.
    @Test func cuttingEverythingLeavesNoSections() async throws {
        let fixture = try SessionFixture()
        let session = try await ProjectSession.open(fixture.dir, watch: false)
        try await session.applySection(.init(startMs: 3500, endMs: 5000, mode: .video), expected: session.state().base)
        try await session.removeWords(0...(SessionFixture.words.count - 1), wordsDigest: await session.content.wordsDigest)
        let project = try fixture.store.load()
        #expect(project.cuts.isEmpty && project.compositionSections == nil)
    }

    @Test func cutRestore() async throws {
        let fixture = try SessionFixture()
        let session = try await ProjectSession.open(fixture.dir, watch: false)
        let digest = await session.content.wordsDigest
        try await session.applySection(.init(startMs: 3500, endMs: 5000, mode: .video), expected: session.state().base)
        try await session.removeWords(1...2, wordsDigest: digest)
        let moved = try #require(await session.content.timeline.compositionSections.first)
        #expect(moved.startMs < 3500)
        try await session.restoreWords(1...2, wordsDigest: digest)
        let restored = await session.content.timeline
        let segment = try #require(restored.segments.first { $0.sourceIn <= 3.5 && $0.sourceOut > 3.5 })
        let expected = Int(((segment.outputStart + 3.5 - segment.sourceIn) * 1000).rounded())
        #expect(expected > moved.startMs)
        #expect(restored.compositionSections.first?.startMs == expected)
    }

    /// What the Background switch shows must be what was just chosen, also when sound runs on after the picture.
    @Test func backgroundReadsBackWhatWasSet() async throws {
        let fixture = try SessionFixture()
        let session = try await ProjectSession.open(fixture.dir, watch: false)
        let picture = await session.content.map.duration
        var mix = ProjectAudio()
        var late = ProjectAudioTrack(id: UUID(), name: "Late", asset: "late.m4a", referenceSource: nil, offset: picture - 0.5)
        late.sourceDuration = 2.2137
        mix.tracks = [late]
        try await session.setAudioMix(mix, expected: await session.state().base)
        let content = await session.content
        #expect(content.duration > picture + 1)
        let clip = try #require(content.map.entries.last)
        func ms(_ seconds: Double) -> Int { Int((seconds * 1000).rounded()) }
        for range in [0..<ms(content.duration), ms(clip.outputStart)..<ms(clip.outputEnd)] {
            for (cutout, expected) in [(true, PictureBackground.cutout), (false, .recorded)] {
                try await session.setBackground(cutout: cutout, startMs: range.lowerBound, endMs: range.upperBound, expected: await session.state().base)
                #expect(await session.content.background(range) == expected)
            }
        }
        #expect(try fixture.store.load().compositionSections == nil)
    }

    /// Projects with the older cutout of the whole video: it holds without any section.
    @Test func backgroundOfAWholeVideoCutoutReadsBack() async throws {
        let fixture = try SessionFixture()
        try fixture.store.mutate(command: "t") { $0.layout = .cutout; return "t" }
        let session = try await ProjectSession.open(fixture.dir, watch: false), end = Int((await session.content.duration * 1000).rounded())
        #expect(await session.content.background(0..<end) == .cutout)
        try await session.setBackground(cutout: false, startMs: 0, endMs: 1000, expected: await session.state().base)
        #expect(await session.content.background(0..<1000) == .recorded)
        #expect(await session.content.background(1000..<end) == .cutout)
        try await session.setBackground(cutout: false, startMs: 0, endMs: end, expected: await session.state().base)
        #expect(await session.content.background(0..<end) == .recorded)
        try await session.setBackground(cutout: true, startMs: 0, endMs: end, expected: await session.state().base)
        #expect(await session.content.background(0..<end) == .cutout)
        #expect(try fixture.store.load().compositionSections == nil)
    }
}
