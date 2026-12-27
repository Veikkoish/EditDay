@preconcurrency import AVFoundation
import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

private final class FakeCapture: AudioCapturing, @unchecked Sendable {
    nonisolated(unsafe) var startedWith: String??
    nonisolated(unsafe) var file: URL?
    nonisolated(unsafe) var starts = 0
    nonisolated(unsafe) var withoutSpeakers = false
    nonisolated(unsafe) var loudness = 0.5
    func level() -> Double { loudness }
    func start(deviceID: String?, file: URL, withoutSpeakers: Bool) async throws {
        self.withoutSpeakers = withoutSpeakers
        startedWith = .some(deviceID); self.file = file; starts += 1; try Data("x".utf8).write(to: file)
    }
    nonisolated(unsafe) var endedByItself = false
    nonisolated(unsafe) var stopFails = false
    func stop() async throws -> URL {
        if stopFails { throw AudioRecorderError.failed("disk full") }
        return file!
    }
}

private final class StitchLog: @unchecked Sendable { nonisolated(unsafe) var pieces: [AudioStitchPiece] = [] }

@MainActor private final class Disk { var works = false, tries = 0 }

@MainActor @Suite struct VoiceRecordingTests {
    private func wait(_ r: VoiceRecording, until phase: VoiceRecording.Phase) async {
        for _ in 0..<500 where r.phase != phase { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func countsDownThenRecordsFromChosenInputAndSaves() async {
        let fake = FakeCapture()
        let r = VoiceRecording(capture: fake, devices: { [AudioInputDevice(id: "usb", name: "USB Mic")] }, measure: { _ in 3 }, step: .milliseconds(20))
        r.refreshDevices()
        r.selectedDeviceID = "usb"
        var seen: [VoiceRecording.Phase] = []
        var saved: (URL, Double)?
        r.begin(go: { _ in 4.5 }, save: { saved = ($0, $1); return true })
        for _ in 0..<200 where r.phase != .recording {
            if seen.last != r.phase { seen.append(r.phase) }
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(seen.filter { $0 != .idle }.prefix(3) == [.countdown(3), .countdown(2), .countdown(1)])
        #expect(fake.startedWith == .some("usb"))
        r.stop()
        await wait(r, until: .idle)
        #expect(saved?.1 == 4.5)
        #expect(saved != nil)
    }

    /// The timeline draws this while recording, and still while the take is paused.
    @Test func theWaveformGrowsWhileRecording() async throws {
        let fake = FakeCapture()
        let r = VoiceRecording(capture: fake, devices: { [] }, measure: { _ in 2 }, step: .milliseconds(5))
        r.begin(go: { _ in 4 }, save: { _, _ in true })
        #expect(r.waveform.isEmpty)
        await wait(r, until: .recording)
        let deadline = ContinuousClock.now + .seconds(60)
        while r.elapsed < 0.2, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        let early = try #require(r.waveform.first)
        #expect(early.span.range.lowerBound == 4 && early.peaks.contains(127) && fake.withoutSpeakers)
        while (r.waveform.first?.peaks.count ?? 0) <= early.peaks.count, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        let later = try #require(r.waveform.first)
        #expect(later.peaks.count > early.peaks.count && later.span.range.upperBound > early.span.range.upperBound)
        r.pause()
        await wait(r, until: .paused)
        #expect(r.waveform.first?.span.range == 4..<6 && (r.waveform.first?.peaks.count ?? 0) >= later.peaks.count)
        r.stop()
        await wait(r, until: .idle)
        #expect(r.waveform.isEmpty)
    }

    @Test func cancellingTheCountdownRecordsNothing() async {
        let fake = FakeCapture()
        let r = VoiceRecording(capture: fake, step: .milliseconds(50))
        r.begin(go: { _ in 0 }, save: { _, _ in Issue.record("must not save"); return true })
        try? await Task.sleep(for: .milliseconds(20))
        r.stop()
        await wait(r, until: .idle)
        #expect(fake.file == nil)
    }

    @Test func quittingWarnsOnlyWhileSomethingWouldBeLost() async {
        let r = VoiceRecording(capture: FakeCapture(), measure: { _ in 2 }, step: .milliseconds(20))
        func title() -> String? { QuitWarning.make(voice: r, exporting: false, uploading: false)?.title }
        #expect(title() == nil)
        r.begin(go: { _ in 0 }, save: { _, _ in true })
        await wait(r, until: .countdown(3))
        #expect(title() == nil, "nothing is recorded during the first countdown")
        await wait(r, until: .recording)
        #expect(title() == "Quit and lose the voice-over?")
        r.pause()
        #expect(title() != nil)
        await wait(r, until: .paused)
        #expect(title() != nil)
        r.stop()
        await wait(r, until: .idle)
        #expect(title() == nil)
        #expect(QuitWarning.make(voice: r, exporting: true, uploading: false)?.title == "Quit during an export?")
        #expect(QuitWarning.make(voice: nil, exporting: true, uploading: true)?.title == "Quit during an upload?")
    }

    /// The cutout used to be quit in the middle without a word.
    @Test func quittingWarnsAboutAnyRunningWork() {
        func message(_ working: [String]) -> String? { QuitWarning.make(voice: nil, exporting: false, uploading: false, working: working)?.message }
        #expect(message([]) == nil)
        #expect(message(["Cutting out person"]) == "“Cutting out person” is not finished. Quitting stops it.")
        #expect(message(["Cutting out person", "Transcribing", "Reversing clip"])
            == "“Cutting out person” and 2 other tasks are not finished. Quitting stops them.")
    }

    @Test func missingSelectedInputFallsBackToDefault() {
        let r = VoiceRecording(capture: FakeCapture(), devices: { [] })
        r.selectedDeviceID = "gone"
        r.refreshDevices()
        #expect(r.selectedDeviceID == nil)
    }

    @Test func pauseThenResumeContinuesFromTakeEndAndReplaceFromPlayhead() async {
        let fake = FakeCapture(), log = StitchLog()
        let r = VoiceRecording(capture: fake, devices: { [] }, measure: { _ in 2 },
                               stitch: { pieces, out in log.pieces = pieces; try Data("y".utf8).write(to: out) },
                               step: .milliseconds(5))
        var playhead = 10.0
        var requested: [Double?] = []
        var halts = 0
        var saved: Double?
        r.begin(go: { from in requested.append(from); return from ?? playhead }, halt: { halts += 1 }, save: { _, t in saved = t; return true })
        await wait(r, until: .recording)
        r.pause()
        await wait(r, until: .paused)
        #expect(r.take.end == 12)
        r.resume()
        await wait(r, until: .recording)
        r.pause()
        await wait(r, until: .paused)
        #expect(r.take.end == 14)
        playhead = 11
        r.replace()
        await wait(r, until: .recording)
        r.pause()
        await wait(r, until: .paused)
        r.stop()
        await wait(r, until: .idle)
        #expect(requested == [nil, 12, nil])
        #expect(halts == 3)
        #expect(fake.starts == 3)
        #expect(saved == 10)
        #expect(log.pieces.map(\.start) == [10, 11, 13])
        #expect(log.pieces.map(\.duration) == [1, 2, 1])
        #expect(log.pieces.last?.sourceStart == 1)
    }

    /// The recorded files used to be deleted whether or not the take had reached the project.
    @Test func aTakeThatCannotBeSavedIsKept() async throws {
        let fake = FakeCapture()
        let r = VoiceRecording(capture: fake, devices: { [] }, measure: { _ in 2 }, step: .milliseconds(5))
        let disk = Disk()
        r.begin(go: { _ in 1 }, save: { file, _ in disk.tries += 1; return disk.works && FileManager.default.fileExists(atPath: file.path) })
        await wait(r, until: .recording)
        r.stop()
        await wait(r, until: .paused)
        let file = try #require(fake.file)
        #expect(r.saveFailed && r.errorMessage != nil && !r.take.isEmpty && FileManager.default.fileExists(atPath: file.path))
        disk.works = true
        r.stop()
        await wait(r, until: .idle)
        #expect(disk.tries == 2 && !r.saveFailed && r.errorMessage == nil && r.take.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aTakeThatCannotBeJoinedIsKeptUntilDiscarded() async throws {
        let fake = FakeCapture()
        let r = VoiceRecording(capture: fake, devices: { [] }, measure: { _ in 2 },
                               stitch: { _, _ in throw AudioRecorderError.failed("no room") }, step: .milliseconds(5))
        r.begin(go: { from in from ?? 0 }, save: { _, _ in Issue.record("must not save"); return true })
        await wait(r, until: .recording)
        r.pause()
        await wait(r, until: .paused)
        r.resume()
        await wait(r, until: .recording)
        r.stop()
        await wait(r, until: .paused)
        #expect(r.saveFailed && r.take.pieces.count == 2)
        let files = r.take.files
        r.discard()
        #expect(r.phase == .idle && files.count == 2 && !files.contains { FileManager.default.fileExists(atPath: $0.path) })
    }

    /// Stop used to wait forever once the microphone had been unplugged.
    @Test func aRecordingThatEndsByItselfPausesWithItsTake() async {
        let fake = FakeCapture()
        let r = VoiceRecording(capture: fake, devices: { [] }, measure: { _ in 2 }, step: .milliseconds(5))
        var saved: Double?
        r.begin(go: { _ in 3 }, save: { _, t in saved = t; return true })
        await wait(r, until: .recording)
        fake.endedByItself = true
        await wait(r, until: .paused)
        #expect(r.phase == .paused && r.take.end == 5 && r.errorMessage != nil)
        r.stop()
        await wait(r, until: .idle)
        #expect(saved == 3)
    }

    @Test func aFailedStopKeepsWhatWasWritten() async {
        let fake = FakeCapture()
        fake.stopFails = true
        let r = VoiceRecording(capture: fake, devices: { [] }, measure: { _ in 2 }, step: .milliseconds(5))
        var saved = false
        r.begin(go: { _ in 0 }, save: { _, _ in saved = true; return true })
        await wait(r, until: .recording)
        r.stop()
        await wait(r, until: .idle)
        #expect(saved)
    }

    /// "The take up to there is kept" was shown even when nothing of the last part could be read.
    @Test func aLostPartOfATakeIsNotCalledKept() async {
        let fake = FakeCapture()
        let r = VoiceRecording(capture: fake, devices: { [] }, measure: { _ in fake.stopFails ? nil : 2 }, step: .milliseconds(5))
        r.begin(go: { $0 ?? 0 }, save: { _, _ in true })
        await wait(r, until: .recording)
        r.pause()
        await wait(r, until: .paused)
        r.resume()
        await wait(r, until: .recording)
        fake.stopFails = true
        fake.endedByItself = true
        await wait(r, until: .paused)
        #expect(r.take.end == 2)
        #expect(r.errorMessage?.contains("last part was lost") == true)
    }

    /// The end that arrives before anyone asked for it is handed out by the next stop.
    @Test func theRecorderRemembersThatItEnded() async throws {
        let recorder = AudioRecorder(), url = URL(fileURLWithPath: "/tmp/take.m4a")
        #expect(!recorder.endedByItself)
        recorder.fileOutput(AVCaptureAudioFileOutput(), didFinishRecordingTo: url, from: [], error: nil)
        #expect(recorder.endedByItself)
        #expect(try await recorder.stop() == url)
        #expect(!recorder.endedByItself)
    }

    @Test func cancellingAResumeCountdownKeepsTheTakePaused() async {
        let r = VoiceRecording(capture: FakeCapture(), devices: { [] }, measure: { _ in 1 }, step: .milliseconds(30))
        r.begin(go: { $0 ?? 0 }, save: { _, _ in true })
        await wait(r, until: .recording)
        r.pause()
        await wait(r, until: .paused)
        r.resume()
        try? await Task.sleep(for: .milliseconds(10))
        r.stop()
        await wait(r, until: .paused)
        #expect(r.phase == .paused)
        #expect(r.take.end == 1)
    }
}

@Suite struct VoiceTakeTests {
    private let a = URL(filePath: "/tmp/a.m4a"), b = URL(filePath: "/tmp/b.m4a")

    @Test func laterSegmentOverwritesTheMiddleOfAnEarlierOne() {
        var take = VoiceTake()
        take.add(file: a, start: 0, duration: 10)
        take.add(file: b, start: 3, duration: 2)
        #expect(take.pieces == [
            AudioStitchPiece(file: a, sourceStart: 0, start: 0, duration: 3),
            AudioStitchPiece(file: b, sourceStart: 0, start: 3, duration: 2),
            AudioStitchPiece(file: a, sourceStart: 5, start: 5, duration: 5),
        ])
        #expect(take.end == 10)
        #expect(take.singleWholeFile == nil)
    }

    @Test func replacingFromBeforeTheTakeMovesItsStart() {
        var take = VoiceTake()
        take.add(file: a, start: 5, duration: 2)
        take.add(file: b, start: 4, duration: 4)
        #expect(take.pieces == [AudioStitchPiece(file: b, sourceStart: 0, start: 4, duration: 4)])
        #expect(take.start == 4)
        #expect(take.singleWholeFile == b)
        #expect(take.files == [a, b])
    }
}
