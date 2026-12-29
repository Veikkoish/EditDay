import AVFoundation
import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// The fixture's video is 6 s long with a 440 Hz tone that gets a step louder every quarter second, so a wrong part of
/// the sound has a wrong level.
@Suite(.heavyMedia) struct ExtractAudioSessionTests {
    private let mic = UUID()

    private func fixture(_ edit: (inout Project) -> Void = { _ in }) async throws -> (SessionFixture, ProjectSession) {
        let f = try SessionFixture(video: true)
        let video = f.dir.appendingPathComponent("media/a.mp4"), plain = f.dir.appendingPathComponent("media/plain.mp4")
        try FileManager.default.moveItem(at: video, to: plain)
        try ffmpeg(["-i", plain.path, "-f", "lavfi", "-i", "aevalsrc='0.02*(1+floor(4*t))*sin(2*PI*440*t)':d=6:s=48000",
                    "-map", "0:v", "-map", "1:a", "-c:v", "copy", "-c:a", "aac", video.path])
        try SessionFixture.writeWAV(to: f.dir.appendingPathComponent("assets/audio/mic.wav"), seconds: 8, tones: [1.4...2.1, 3.9...4.6, 5.2...7])
        try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 1, out: 2), Cut(id: "c2", source: "a", in: 3, out: 5),
                      Cut(id: "c3", source: "a", in: 5, out: 6)]
            edit(&p)
            return "setup"
        }
        return (f, try await ProjectSession.open(f.dir, watch: false))
    }

    private func ffmpeg(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try #require(ffmpegPath))
        process.arguments = ["-y", "-v", "error"] + arguments
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    private func link(_ p: inout Project) {
        var track = ProjectAudioTrack(id: mic, name: "Mic.wav", asset: "assets/audio/mic.wav", referenceSource: "a", offset: -0.5)
        track.sourceDuration = 8
        track.level.gainDB = -6
        var mix = ProjectAudio()
        mix.camera.muted = true
        mix.tracks = [track]
        p.audioMix = mix
    }

    private func overlay(_ p: inout Project, sound: Bool? = true) {
        var video = Cutaway(id: "v", start: .t(0.5), end: .t(2), kind: .video, asset: "media/a.mp4")
        video.lane = -1
        video.manualRange = 0.5...2
        video.mediaOffset = 1.25
        video.includeAudio = sound
        p.cutaways = [video]
    }

    /// The whole edit's sound, as heard.
    private func heard(_ session: ProjectSession) async throws -> [Float] {
        let out = session.directory.appendingPathComponent("derived/heard-\(UUID().uuidString).wav")
        _ = try await Transcribe.liveTimelineAudio(await session.content.inputs, out)
        return try samples(out)
    }

    private func samples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    /// Largest level difference over 20 ms windows, away from the clip edges in `joins` (10 ms ramps). Levels rather
    /// than samples: the composition itself places 44.1 kHz sound up to a millisecond off when a clip is split.
    private func difference(_ a: [Float], _ b: [Float], joins: [Double]) -> Float {
        var worst: Float = abs(Float(a.count - b.count)) / 16_000
        let window = 320
        for start in stride(from: 0, to: min(a.count, b.count) - window, by: window) {
            let from = Double(start) / 16_000
            if joins.contains(where: { $0 > from - 0.015 && $0 < from + 0.035 }) { continue }
            func level(_ s: [Float]) -> Float { (s[start..<start + window].reduce(0) { $0 + $1 * $1 } / Float(window)).squareRoot() }
            worst = max(worst, abs(level(a) - level(b)))
        }
        return worst
    }

    private func loudest(_ s: [Float]) -> Float { s.map(abs).max() ?? 0 }

    @Test(.enabled(if: hasFFmpeg)) func overlaySoundMovesToItsOwnTrack() async throws {
        let (f, session) = try await fixture { p in
            overlay(&p)
            var mix = ProjectAudio()
            mix.camera.muted = true
            p.audioMix = mix
        }
        defer { withExtendedLifetime(f) {} }
        let before = await session.snapshot, sound = try await heard(session)
        let (after, id) = try await session.extractAudio(from: .clip(.graphic("v")), expected: EditBase(before))
        let track = try #require(after.project.audioMix?.tracks.first)
        #expect(track.id == id && track.offset == 0.5 && track.referenceSource == nil && track.name == "a sound")
        #expect(abs((track.sourceDuration ?? 0) - 1.5) < 1e-6)
        #expect(track.asset.hasPrefix("assets/audio/") && track.asset.hasSuffix(".wav"))
        #expect(after.project.cutaways[0].includeAudio != true)
        #expect(after.version == before.version + 1)
        #expect(await session.activity.last?.command == "extract-audio")
        #expect(loudest(sound) > 0.05)
        #expect(difference(sound, try await heard(session), joins: [0.5, 2]) < 0.005)
        let undone = try await session.undo()
        #expect(undone.project.sameContent(as: before.project))
    }

    @Test(.enabled(if: hasFFmpeg)) func aPartKeepsItsPlaceUnlessMoved() async throws {
        let (f, session) = try await fixture { overlay(&$0, sound: nil) }
        defer { withExtendedLifetime(f) {} }
        // The overlay starts at 0.5 s with media second 1.25.
        let first = try await session.extractAudio(from: .clip(.graphic("v")), options: .init(range: 1.75...2.25),
                                                   expected: EditBase(await session.snapshot))
        let track = try #require(first.snapshot.project.audioMix?.tracks.first)
        #expect(abs(track.offset - 1) < 1e-9 && abs((track.sourceDuration ?? 0) - 0.5) < 1e-9)
        let second = try await session.extractAudio(from: .clip(.graphic("v")), options: .init(range: 1.75...2.25, at: 1.2),
                                                    expected: EditBase(first.snapshot))
        let third = try await session.extractAudio(from: .media("media/a.mp4"), options: .init(range: 0...0.5, at: 3),
                                                   expected: EditBase(second.snapshot))
        // The second overlaps the first and gets a new row; the third fits on the first row.
        #expect(third.snapshot.project.audioMix?.tracks.map(\.lane) == [0, 1, 0])
        #expect(third.snapshot.project.audioMix?.tracks.map(\.offset) == [1, 1.2, 3])
    }

    @Test(.enabled(if: hasFFmpeg)) func loopingOverlayKeepsItsWholeSound() async throws {
        let (f, session) = try await fixture { p in
            overlay(&p)
            p.cutaways[0].mediaOffset = 5.5
            var mix = ProjectAudio()
            mix.camera.muted = true
            p.audioMix = mix
        }
        defer { withExtendedLifetime(f) {} }
        let sound = try await heard(session)
        let after = try await session.extractAudio(from: .clip(.graphic("v")), expected: EditBase(await session.snapshot))
        #expect(abs((after.snapshot.project.audioMix?.tracks.first?.sourceDuration ?? 0) - 1.5) < 0.05)
        #expect(difference(sound, try await heard(session), joins: [0.5, 1, 2]) < 0.005)
    }

    @Test(.enabled(if: hasFFmpeg)) func cameraSoundLeavesTheClip() async throws {
        let (f, session) = try await fixture { p in
            var mix = ProjectAudio()
            mix.camera.gainDB = -4
            p.audioMix = mix
        }
        defer { withExtendedLifetime(f) {} }
        let sound = try await heard(session)
        let after = try await session.extractAudio(from: .clip(.picture("c2")), expected: EditBase(await session.snapshot)).snapshot
        let track = try #require(after.project.audioMix?.tracks.first)
        #expect(track.offset == 1 && track.sourceDuration == 2 && track.level.gainDB == -4)
        #expect(after.project.cuts.map(\.includeAudio) == [nil, false, nil])
        #expect(difference(sound, try await heard(session), joins: [1, 3]) < 0.005)
    }

    /// The camera is muted and a separately recorded mic plays instead. Taking the clip's sound must leave that recording whole:
    /// it used to be cut out of its track, with the copy in the hole, so trimming the copy silenced the mic.
    @Test(.enabled(if: hasFFmpeg)) func extractingLeavesTheLinkedRecordingAlone() async throws {
        let (f, session) = try await fixture { link(&$0) }
        defer { withExtendedLifetime(f) {} }
        let before = await session.snapshot, sound = try await heard(session)
        let (after, id) = try await session.extractAudio(from: .clip(.picture("c2")), expected: EditBase(before))
        let mix = try #require(after.project.audioMix), track = try #require(mix.tracks.first { $0.id == id })
        var linked = mix.tracks.filter { $0.referenceSource == "a" }
        for i in linked.indices { linked[i].lane = nil }
        #expect(linked == before.project.audioMix?.tracks)
        // The camera's own sound, on a row of its own, as silent as the camera is.
        #expect(track.name == "a sound" && track.offset == 1 && track.level.muted)
        let map = TimelineMap(cuts: TimelineBuilder.effectiveCuts(after.project))
        #expect(AudioLanes.rows(mix.tracks, map: map) == [[mic], [id]])
        #expect(loudest(sound) > 0.05)
        #expect(difference(sound, try await heard(session), joins: []) < 0.005)
        // Losing the copy loses nothing of the mic.
        var without = mix
        without.tracks.removeAll { $0.id == id }
        _ = try await session.setAudioMix(without, expected: EditBase(after))
        #expect(difference(sound, try await heard(session), joins: []) < 0.005)
        _ = try await session.undo()
        #expect(try await session.undo().project.sameContent(as: before.project))
    }

    /// Also where the recording has a gap that the sound would fit in.
    @Test(.enabled(if: hasFFmpeg)) func extractedSoundNeverSharesARowWithALinkedRecording() async throws {
        let (f, session) = try await fixture { p in
            link(&p)
            p.audioMix?.tracks[0].trimOut = 2
        }
        defer { withExtendedLifetime(f) {} }
        let (after, id) = try await session.extractAudio(from: .clip(.picture("c2")), expected: EditBase(await session.snapshot))
        let map = TimelineMap(cuts: TimelineBuilder.effectiveCuts(after.project))
        #expect(AudioLanes.rows(after.project.audioMix?.tracks ?? [], map: map) == [[mic], [id]])
    }

    /// Picking one sound out of a clip must not take the rest of its sound, such as the voice, with it.
    @Test(.enabled(if: hasFFmpeg)) func aPartIsCopiedAndTheClipStaysAudible() async throws {
        let (f, session) = try await fixture { p in
            link(&p)
            p.compositionSections = [.init(startMs: 500, endMs: 2500, mode: .hidden)]
        }
        defer { withExtendedLifetime(f) {} }
        let before = await session.snapshot.project
        let part = try await session.extractAudio(from: .clip(.picture("c2")), options: .init(range: 3.5...4),
                                                  expected: EditBase(await session.snapshot))
        #expect(part.snapshot.project.cuts == before.cuts)
        let linked = part.snapshot.project.audioMix?.tracks.filter { $0.referenceSource == "a" } ?? []
        #expect(linked.map(\.id) == [mic] && linked.first?.trimIn == nil && linked.first?.trimOut == nil)
        #expect(part.snapshot.project.audioMix?.tracks.count == 2)
        // Spelling out the whole clip (as the sheet does) counts as taking all of it.
        let cut = try #require(before.cuts.first { $0.id == "c2" })
        let whole = try await session.extractAudio(from: .clip(.picture("c2")), options: .init(range: cut.in...cut.out),
                                                   expected: EditBase(part.snapshot))
        #expect(whole.snapshot.project.cuts != before.cuts)
        #expect(whole.snapshot.project.compositionSections == before.compositionSections)
    }

    /// A part of a recording takes its volume points along, in the new file's seconds.
    @Test(.enabled(if: hasFFmpeg)) func aPartTakesItsVolumePoints() async throws {
        let points = [VolumeKeyframe(time: 4, gainDB: -20), VolumeKeyframe(time: 4.5, gainDB: 0)]
        let (f, session) = try await fixture { p in
            link(&p)
            p.audioMix?.tracks[0].volumeKeyframes = points
        }
        defer { withExtendedLifetime(f) {} }
        // The recording starts half a second before the clip, so 3.5 s of the clip is second 4 of it.
        let (after, id) = try await session.extractAudio(from: .clip(.picture("c2")), options: .init(range: 3.5...4), expected: EditBase(await session.snapshot))
        let part = try #require(after.project.audioMix?.tracks.first { $0.id == id })
        #expect(part.volumeKeyframes?.map(\.gainDB) == [-20, 0] && part.volumeKeyframes?.map(\.time) == [0, 0.5])
        #expect(!part.isVoice, "a picked sound is not known to be speech")
        // A shorter part of that track again.
        let (shorter, same) = try await session.extractAudio(from: .clip(.audio(id)), options: .init(range: 0.25...0.5), expected: EditBase(after))
        let curve = VolumeCurve(shorter.project.audioMix?.tracks.first { $0.id == same }?.volumeKeyframes)
        #expect(abs(curve.amplitude(at: 0) - 0.55) < 1e-6 && curve.amplitude(at: 0.25) == 1)
    }

    @Test(.enabled(if: hasFFmpeg)) func existingTrackIsProcessedInPlace() async throws {
        let id = UUID()
        let (f, session) = try await fixture { p in
            var track = ProjectAudioTrack(id: id, name: "Memo", asset: "assets/audio/mic.wav", referenceSource: nil, offset: 2)
            track.sourceDuration = 8
            track.trimIn = 1
            track.trimOut = 3
            track.fades = ClipFades(fadeIn: 0.2, fadeOut: 0.1)
            track.volumeKeyframes = [VolumeKeyframe(time: 1, gainDB: -20), VolumeKeyframe(time: 3, gainDB: 0)]
            track.duck = AudioDuck(by: 8)
            var mix = ProjectAudio()
            mix.tracks = [track]
            p.audioMix = mix
        }
        defer { withExtendedLifetime(f) {} }
        let base = EditBase(await session.snapshot)
        await #expect(throws: PipelineError.self) { try await session.extractAudio(from: .clip(.audio(id)), expected: base) }
        let (after, same) = try await session.extractAudio(from: .clip(.audio(id)), options: .init(normalize: true), expected: base)
        let track = try #require(after.project.audioMix?.tracks.first)
        #expect(same == id && track.id == id && track.asset != "assets/audio/mic.wav")
        #expect(track.offset == 2 && track.trimIn == 1 && track.trimOut == 3 && track.fades == ClipFades(fadeIn: 0.2, fadeOut: 0.1))
        #expect(track.volumeKeyframes?.map(\.time) == [1, 3] && track.duck == AudioDuck(by: 8))
        #expect(abs(loudest(try samples(f.dir.appendingPathComponent(track.asset))) - 0.501) < 0.005)
    }

    @Test(.enabled(if: hasFFmpeg)) func refusalsLeaveNothingBehind() async throws {
        let (f, session) = try await fixture { p in
            p.cuts[0].speed = 2
            overlay(&p)
        }
        defer { withExtendedLifetime(f) {} }
        try Data("x".utf8).write(to: f.sb.root.appendingPathComponent("outside.wav"))
        try FileManager.default.createSymbolicLink(at: f.dir.appendingPathComponent("media/link.wav"),
                                                   withDestinationURL: f.sb.root.appendingPathComponent("outside.wav"))
        try ffmpeg(["-i", f.dir.appendingPathComponent("media/a.mp4").path, "-an", "-c:v", "copy",
                    f.dir.appendingPathComponent("media/mute.mp4").path])
        let old = EditBase(await session.snapshot)
        for (source, options) in [
            (.clip(.picture("c1")), .init()), (.clip(.caption("x")), .init()), (.clip(.graphic("none")), .init()),
            (.media("../outside.wav"), .init()), (.media("/etc/hosts"), .init()), (.media("media/link.wav"), .init()), (.media("media/none.mp4"), .init()),
            (.media("media/mute.mp4"), .init()), (.media("media/a.mp4"), .init(range: 9...10)), (.media("media/a.mp4"), .init(at: -1)),
        ] as [(AudioExtractionSource, AudioExtractionOptions)] {
            do {
                _ = try await session.extractAudio(from: source, options: options, expected: old)
                Issue.record("expected a refusal for \(source)")
            } catch {
                guard case .user = error else { Issue.record("\(source): \(error)"); continue }
            }
        }
        _ = try await session.setVideoAudio(id: "v", enabled: false, expected: old)
        do {
            _ = try await session.extractAudio(from: .clip(.graphic("v")), expected: old)
            Issue.record("expected a stale edit")
        } catch { #expect(error == ProjectSession.staleEdit) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.dir.appendingPathComponent("assets/audio").path) == ["mic.wav"])
    }

    @Test(.enabled(if: hasFFmpeg)) func foundSoundsUseTheClipsOwnSeconds() async throws {
        let (f, session) = try await fixture { link(&$0) }
        defer { withExtendedLifetime(f) {} }
        let file = try await session.findSounds(in: .media("assets/audio/mic.wav"))
        #expect(file.count == 3 && file.allSatisfy { abs(($0.toneHz ?? 0) - 440) < 8 })
        #expect(zip(file, [1.4, 3.9, 5.2]).allSatisfy { abs($0.0.start - $0.1) < 0.01 })
        // Recording second 3.9 is camera second 3.4, inside c2 (3–5 s); the one before ends at 1.6, the next starts at 4.7.
        let clip = try await session.findSounds(in: .clip(.picture("c2")))
        #expect(zip(clip, [3.4, 4.7]).allSatisfy { abs($0.0.start - $0.1) < 0.01 } && clip.count == 2)
    }

    /// Footage is imported as a link to where it already is.
    @Test(.enabled(if: hasFFmpeg)) func linkedFootageOutsideTheProjectWorks() async throws {
        let (f, session) = try await fixture()
        defer { withExtendedLifetime(f) {} }
        let video = f.dir.appendingPathComponent("media/a.mp4"), away = f.sb.root.appendingPathComponent("away.mp4")
        try FileManager.default.moveItem(at: video, to: away)
        try FileManager.default.createSymbolicLink(at: video, withDestinationURL: away)
        let first = try await session.extractAudio(from: .clip(.picture("c2")), expected: EditBase(await session.snapshot))
        let second = try await session.extractAudio(from: .media("media/a.mp4"), expected: EditBase(first.snapshot))
        #expect(second.snapshot.project.audioMix?.tracks.count == 2)
    }
}
