import EditDayCore
@testable import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

struct RenderTrackSettingsTests {
    /// A finished video could not be published after a suggestion was dismissed, though nothing in it had changed.
    @Test func dismissingASuggestionKeepsTheExport() async throws {
        let f = try SessionFixture()
        let project = try f.store.load(), output = f.dir.appendingPathComponent("renders/output.mp4")
        try Data("test render".utf8).write(to: output)
        var record = RenderRecord(report: ExportReport(file: output, duration: 6, loudnessIn: nil, loudnessOut: nil, gainDB: 0, elapsed: 0),
            preset: "final", preview: false, timelineDuration: 6, captionCount: 0, projectVersion: project.version)
        record.contentKey = RenderRecord.contentKey(project, projectDir: f.dir)
        try TranscriptFiles.write(record, to: f.dir.appendingPathComponent(RenderProject.recordFile))
        let session = try await ProjectSession.open(f.dir, watch: false)
        let first = try #require(EditorSuggestions.list(await session.content).first)
        try await session.dismissSuggestion(id: first.id, expected: await session.state().base, wordsDigest: try #require(await session.content.wordsDigest))
        #expect(try f.store.load().version == project.version + 1)
        #expect(try RenderSource.resolve(projectDir: f.dir).file == output)
        try f.store.mutate(command: "style") { $0.style = "bold"; return "style" }
        #expect(throws: PublishError.self) { try RenderSource.resolve(projectDir: f.dir) }
    }

    /// The words are not in project.json, so hearing them again has to count as well.
    @Test func otherWordsNeedANewExport() throws {
        let f = try SessionFixture(), project = try f.store.load()
        let before = RenderRecord.contentKey(project, projectDir: f.dir)
        #expect(before != nil && before == RenderRecord.contentKey(project, projectDir: f.dir))
        try TranscriptFiles.write(WordTranscript(engine: "fake", source: "a", words: Array(SessionFixture.words.dropLast())),
                                  to: f.dir.appendingPathComponent(TranscriptFiles.wordsFile))
        #expect(before != RenderRecord.contentKey(project, projectDir: f.dir))
    }

    @Test func legacyRenderWorksOnlyWithDefaultSettingsAndLocksDoNotInvalidate() throws {
        let f = try SessionFixture()
        let project = try f.store.load()
        let output = f.dir.appendingPathComponent("renders/output.mp4")
        try Data("test render".utf8).write(to: output)
        var record = RenderRecord(report: ExportReport(file: output, duration: 6, loudnessIn: nil, loudnessOut: nil, gainDB: 0, elapsed: 0),
            preset: "final", preview: false, timelineDuration: 6, captionCount: 0, projectVersion: project.version)
        let file = f.dir.appendingPathComponent(RenderProject.recordFile)
        try TranscriptFiles.write(record, to: file)
        #expect(try RenderSource.resolve(projectDir: f.dir).file == output)
        var state = EditorTrackState()
        state.locked = [-1]; state.addedVideoTracks = 2
        try state.save(directory: f.dir)
        #expect(throws: PublishError.self) { try RenderSource.resolve(projectDir: f.dir) }
        record.trackSignature = ""
        record.fileIdentity = ContentHashCache.fileIdentity(output)
        try TranscriptFiles.write(record, to: file)
        #expect(try RenderSource.resolve(projectDir: f.dir).file == output)
        state.hidden = [-1]
        try state.save(directory: f.dir)
        #expect(throws: PublishError.self) { try RenderSource.resolve(projectDir: f.dir) }
        record.trackSignature = state.renderSignature
        try TranscriptFiles.write(record, to: file)
        #expect(try RenderSource.resolve(projectDir: f.dir).file == output)
        state.muted = [-2]
        try state.save(directory: f.dir)
        #expect(throws: PublishError.self) { try RenderSource.resolve(projectDir: f.dir) }
        #expect(try RenderInputs.load(project: project, projectDir: f.dir).trackSignature == state.renderSignature)
        record.trackSignature = state.renderSignature
        try TranscriptFiles.write(record, to: file)
        #expect(try RenderSource.resolve(projectDir: f.dir).file == output)
        try Data("replacement".utf8).write(to: output, options: .atomic)
        #expect(throws: PublishError.self) { try RenderSource.resolve(projectDir: f.dir) }
    }
}
