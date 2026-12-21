import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

private final class FakeCapture: AudioCapturing, @unchecked Sendable {
    nonisolated(unsafe) var startedWith: String??
    nonisolated(unsafe) var file: URL?
    func start(deviceID: String?, file: URL) async throws { startedWith = .some(deviceID); self.file = file; try Data("x".utf8).write(to: file) }
    func stop() async throws -> URL { file! }
}

@MainActor @Suite struct VoiceRecordingTests {
    private func wait(_ r: VoiceRecording, until phase: VoiceRecording.Phase) async {
        for _ in 0..<500 where r.phase != phase { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func countsDownThenRecordsFromChosenInputAndSaves() async {
        let fake = FakeCapture()
        let r = VoiceRecording(capture: fake, devices: { [AudioInputDevice(id: "usb", name: "USB Mic")] }, step: .milliseconds(20))
        r.refreshDevices()
        r.selectedDeviceID = "usb"
        var seen: [VoiceRecording.Phase] = []
        var saved: (URL, Double)?
        r.begin(go: { 4.5 }, save: { saved = ($0, $1) })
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
        r.begin(go: { 0 }, save: { _, _ in Issue.record("must not save") })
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
}
