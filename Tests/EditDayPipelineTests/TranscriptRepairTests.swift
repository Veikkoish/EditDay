import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// Opening a project makes a damaged or missing `words.json` again.
@Suite struct TranscriptRepairTests {
    private func opened(_ damage: (SpeechFixture, URL) throws -> Void) async throws -> (SpeechFixture, WordTranscript, [String]) {
        let f = try SpeechFixture()
        _ = try await Transcribe(paths: f.sb.paths, engineFactory: { _, _ in FakeEngine() }, extractAudio: { _, _ in 5 }).run(projectDir: f.dir)
        let session = try await ProjectSession.open(f.dir, watch: false)
        _ = try await session.setWordText(0, text: "Howdy", wordsDigest: await session.content.wordsDigest,
                                          expected: EditBase(await session.snapshot))
        let url = f.dir.appendingPathComponent(TranscriptFiles.wordsFile)
        let before = try TranscriptFiles.read(WordTranscript.self, url)
        try damage(f, url)
        let again = try await ProjectSession.open(f.dir, watch: false)
        return (f, before, await again.content.transcript.map(\.text))
    }

    @Test(arguments: [true, false]) func wordsComeBackWithTheirCorrections(damaged: Bool) async throws {
        let (f, before, words) = try await opened { _, url in
            if damaged { try Data("{\"wor".utf8).write(to: url) } else { try FileManager.default.removeItem(at: url) }
        }
        #expect(words == before.words.map(\.text) && words.first == "Howdy")
        #expect(try TranscriptFiles.read(WordTranscript.self, f.dir.appendingPathComponent(TranscriptFiles.wordsFile)) == before)
    }

    @Test func withoutTheEnginesTranscriptTheProjectStillOpens() async throws {
        let (f, _, words) = try await opened { f, url in
            try Data("{\"wor".utf8).write(to: url)
            for raw in TranscriptFiles.rawFiles(projectDir: f.dir) { try FileManager.default.removeItem(at: raw) }
        }
        #expect(words.isEmpty)
        #expect(try Data(contentsOf: f.dir.appendingPathComponent(TranscriptRepair.damagedFile)) == Data("{\"wor".utf8))
    }
}
