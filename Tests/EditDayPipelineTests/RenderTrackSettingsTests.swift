import EditDayCore
@testable import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

struct RenderTrackSettingsTests {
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
