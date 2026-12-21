import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

private final class FakeCapture: AudioCapturing, @unchecked Sendable {
    nonisolated(unsafe) var startedWith: String??
    nonisolated(unsafe) var file: URL?
    nonisolated(unsafe) var starts = 0
    func start(deviceID: String?, file: URL) async throws {
        startedWith = .some(deviceID); self.file = file; starts += 1; try Data("x".utf8).write(to: file)
    }
    func stop() async throws -> URL { file! }
}

private final class StitchLog: @unchecked Sendable { nonisolated(unsafe) var pieces: [AudioStitchPiece] = [] }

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
        r.begin(go: { _ in 4.5 }, save: { saved = ($0, $1) })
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

    @Test func cancellingTheCountdownRecordsNothing() async {
        let fake = FakeCapture()
        let r = VoiceRecording(capture: fake, step: .milliseconds(50))
        r.begin(go: { _ in 0 }, save: { _, _ in Issue.record("must not save") })
        try? await Task.sleep(for: .milliseconds(20))
        r.stop()
        await wait(r, until: .idle)
        #expect(fake.file == nil)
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
        r.begin(go: { from in requested.append(from); return from ?? playhead }, halt: { halts += 1 }, save: { _, t in saved = t })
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

    @Test func cancellingAResumeCountdownKeepsTheTakePaused() async {
        let r = VoiceRecording(capture: FakeCapture(), devices: { [] }, measure: { _ in 1 }, step: .milliseconds(30))
        r.begin(go: { $0 ?? 0 }, save: { _, _ in })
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
