import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia
@testable import EditDayPipeline

@Suite(.heavyMedia) struct PreviewGainTests {
    /// The last export measured the sound at −12 LUFS; the gain follows the loudness chosen now, not the one of that export.
    @Test func theGainFollowsTheChosenLoudness() throws {
        let f = try SessionFixture()
        func write(_ loudness: Double?, gain: Double) throws {
            let measured = loudness.map { Loudness(integratedLUFS: $0, truePeakDBTP: -3, samplePeakDBFS: -3) }
            let record = RenderRecord(report: ExportReport(file: f.dir, duration: 6, loudnessIn: measured, loudnessOut: nil, gainDB: gain, elapsed: 0),
                                      preset: "final", preview: false, timelineDuration: 6, captionCount: 0, projectVersion: 1)
            try TranscriptFiles.write(record, to: f.dir.appendingPathComponent(RenderProject.recordFile))
        }
        func gain(_ chosen: Double?) throws -> Double {
            var project = try f.store.load()
            var mix = ProjectAudio()
            mix.loudness = chosen
            project.audioMix = mix
            return try SessionContent.load(project: project, projectDir: f.dir).renderGainDB
        }
        #expect(try gain(-12) == 0)
        try write(-12, gain: -6)
        #expect(try gain(-18) == -6)
        #expect(try gain(-14) == -2)
        #expect(try gain(-12) == 0)
        // Automatic only ever makes it louder.
        #expect(try gain(nil) == 0)
        try write(-20, gain: 0)
        #expect(try gain(nil) == 6 && gain(-24) == -4)
        // Nothing was measured: what was recorded.
        try write(nil, gain: 0)
        #expect(try gain(-24) == 0)
    }
}
