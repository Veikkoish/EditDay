import EditDayCore
import EditDayServices
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

private final class SoundWeb: HTTPTransport {
    private let answers: [(String, Int, Data)]
    private let seen = Mutex<[String]>([])
    var asked: [String] { seen.withLock { $0 } }
    init(_ answers: [(String, Int, Data)] = []) { self.answers = answers }
    func send(_ request: URLRequest, maxBytes: Int) async throws(SearchError) -> HTTPResponse {
        let url = request.url?.absoluteString ?? ""
        seen.withLock { $0.append(url) }
        guard let found = answers.first(where: { url.contains($0.0) }) else { return HTTPResponse(status: 404, body: Data()) }
        return HTTPResponse(status: found.1, body: found.2)
    }
}

@Suite(.heavyMedia) struct SoundEffectsTests {
    private func folder(_ f: SessionFixture) -> URL { f.sb.root.appendingPathComponent("Movies/sfx") }

    /// A tone after half a second of silence.
    private func file(_ f: SessionFixture, _ name: String, tone: ClosedRange<Double> = 0.5...0.7, seconds: Double = 2) throws -> URL {
        let url = folder(f).appendingPathComponent(name)
        try SessionFixture.writeWAV(to: url, seconds: seconds, tones: [tone])
        return url
    }

    @Test func aFileOfTheUserLandsTrimmedUnderTheVoice() async throws {
        let f = try SessionFixture(), web = SoundWeb()
        _ = try file(f, "my click.wav")
        let edits = AgentEdits(projectDir: f.dir), sounds = SoundEffects(paths: f.sb.paths, transport: web)
        let made = try await edits.addSoundEffect("click", at: 2, sounds: sounds)
        #expect(web.asked.isEmpty)
        let track = try #require(try f.store.load().audioMix?.tracks.first)
        #expect(made.id == track.id.uuidString && track.effect?.kind == "click" && track.voice == false)
        #expect(abs(track.offset + (track.trimIn ?? 0) - 2) < 0.006, "what is heard begins at --at, not the silence in the file")
        #expect((track.trimOut ?? 9) < 0.72 && track.level.gainDB < 0)
        #expect(track.asset.hasPrefix("assets/audio/sfx-") && FileManager.default.fileExists(atPath: f.dir.appendingPathComponent(track.asset).path))
        // The same sound again is the same file, on the same row.
        _ = try await edits.addSoundEffect("click", at: 4, gainDB: -6, sounds: sounds)
        let tracks = try f.store.load().audioMix?.tracks ?? []
        #expect(tracks.map(\.asset) == [track.asset, track.asset] && tracks.last?.level.gainDB == -6)
    }

    @Test func duckingTheMusicLeavesEffectsAlone() async throws {
        let f = try SessionFixture(), sounds = SoundEffects(paths: f.sb.paths, transport: SoundWeb())
        _ = try file(f, "click.wav")
        let edits = AgentEdits(projectDir: f.dir)
        _ = try await edits.importAudio(try file(f, "song.wav"), reference: nil, at: 0)
        _ = try await edits.addSoundEffect("click", at: 2, sounds: sounds)
        _ = try await edits.duck([], by: 12)
        #expect(try f.store.load().audioMix?.tracks.map { $0.duck != nil } == [true, false])
    }

    @Test func nearTheEdgesItNeitherStartsBeforeNorMakesTheVideoLonger() async throws {
        let f = try SessionFixture(), sounds = SoundEffects(paths: f.sb.paths, transport: SoundWeb())
        _ = try file(f, "whoosh.wav", tone: 0.2...1.8)
        let edits = AgentEdits(projectDir: f.dir)
        let length = try await edits.open().content.duration
        _ = try await edits.addSoundEffect("whoosh", at: 0.1, sounds: sounds)
        _ = try await edits.addSoundEffect("whoosh", at: length - 0.1, sounds: sounds)
        let tracks = try f.store.load().audioMix?.tracks ?? []
        #expect(try #require(tracks.first).offset + (tracks[0].trimIn ?? 0) >= -1e-6)
        #expect(try await edits.open().content.duration == length)
        await #expect(throws: PipelineError.self) { try await edits.addSoundEffect("whoosh", at: length + 1, sounds: sounds) }
    }

    @Test func aWebSoundIsKeptAndUsedAgainWithoutAsking() async throws {
        let f = try SessionFixture()
        let wav = try Data(contentsOf: file(f, "../source.wav"))
        let list = Data(#"{"data":[{"id":"fs-1","name":"Toaster Popping","duration":2.7},{"id":"fs-2","name":"Blop Pop Sound","duration":0.2}]}"#.utf8)
        let web = SoundWeb([("/fs-2/stream", 200, Data(#"{"data":{"stream_url":"https://files.example.com/2.mp3?Signature=S"}}"#.utf8)),
                            ("files.example.com", 200, wav), ("lotsofsounds", 200, list)])
        let sounds = SoundEffects(paths: f.sb.paths, transport: web), edits = AgentEdits(projectDir: f.dir)
        let found = try await sounds.search("pop", web: true, limit: 12, projectDir: f.dir)
        #expect(found.results.map(\.title) == ["Blop Pop Sound", "Toaster Popping"])
        _ = try await edits.addSoundEffect("1", at: 1, sounds: sounds)
        let asked = web.asked.count
        _ = try await edits.addSoundEffect("pop", at: 3, sounds: sounds)
        #expect(web.asked.count == asked && !web.asked.contains { $0.contains("openverse") })
        #expect(try f.store.load().audioMix?.tracks.compactMap(\.effect?.kind) == ["pop", "pop"])
        #expect(try await sounds.search("pop").results.map { $0.path != nil } == [true, false], "it is listed once")
    }

    @Test func anotherWordForAKindIsSearchedAsTyped() async throws {
        let f = try SessionFixture()
        _ = try file(f, "notification.wav")
        let wav = try Data(contentsOf: file(f, "../source.wav"))
        let list = Data(#"{"data":[{"id":"fs-1","name":"Notification","duration":1},{"id":"fs-2","name":"Small Bell","duration":3}]}"#.utf8)
        let web = SoundWeb([("/fs-2/stream", 200, Data(#"{"data":{"stream_url":"https://files.example.com/2.mp3"}}"#.utf8)),
                            ("files.example.com", 200, wav), ("lotsofsounds", 200, list)])
        let sounds = SoundEffects(paths: f.sb.paths, transport: web), edits = AgentEdits(projectDir: f.dir)
        _ = try await edits.addSoundEffect("bell", at: 1, sounds: sounds)
        #expect(web.asked.first?.contains("bell") == true && !web.asked.contains { $0.contains("notification") })
        let track = try #require(try f.store.load().audioMix?.tracks.first)
        #expect(track.name.contains("Small Bell") && track.effect?.kind == "chime")
        // Without the web, the folder's other chime is better than nothing.
        let offline = SoundEffects(paths: f.sb.paths, transport: SoundWeb([("lotsofsounds", 500, Data())]))
        #expect(try await offline.pick(.chime, called: "ding").lastPathComponent == "notification.wav")
    }

    @Test func theOtherServiceIsAskedWhenTheFirstFailsAndTheReasonIsSaid() async throws {
        let f = try SessionFixture(), web = SoundWeb([("lotsofsounds", 500, Data()), ("openverse", 429, Data())])
        let found = try await SoundEffects(paths: f.sb.paths, transport: web).search("pop")
        #expect(found.results.isEmpty && found.note?.contains("rate limit") == true && web.asked.count == 2)
        await #expect(throws: PipelineError.self) {
            try await AgentEdits(projectDir: f.dir).addSoundEffect("pop", at: 1, sounds: SoundEffects(paths: f.sb.paths, transport: web))
        }
        #expect(try f.store.load().audioMix == nil)
    }

    @Test func theWholePlanIsOneUndoStep() async throws {
        let f = try SessionFixture(), sounds = SoundEffects(paths: f.sb.paths, transport: SoundWeb())
        _ = try file(f, "whoosh.wav")
        try f.store.mutate(command: "zooms") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 6)]
            p.cuts[0].zoomKeyframes = [ZoomKeyframe(sourceTime: 1, scale: 1), ZoomKeyframe(sourceTime: 1.4, scale: 1.5),
                                       ZoomKeyframe(sourceTime: 3, scale: 1), ZoomKeyframe(sourceTime: 3.4, scale: 1.5)]
            return "zooms"
        }
        let edits = AgentEdits(projectDir: f.dir), before = try f.store.loadSnapshot().version
        #expect(try await edits.soundEffectPlan().cues.map(\.kind) == [.whoosh, .whoosh])
        #expect(try f.store.loadSnapshot().version == before, "a plan changes nothing")
        #expect(try await edits.applySoundEffectPlan(only: [.click], sounds: sounds).version == before)
        #expect(try await edits.applySoundEffectPlan(sounds: sounds).version == before + 1)
        #expect(try f.store.load().audioMix?.tracks.count == 2)
        #expect(try await edits.soundEffectPlan().cues.isEmpty, "a second pass adds nothing")
        _ = try await edits.undo()
        #expect(try f.store.load().audioMix?.tracks.isEmpty != false, "one undo takes them all away")
    }
}
