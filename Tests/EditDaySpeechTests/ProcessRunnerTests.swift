import Foundation
import Testing
@testable import EditDaySpeech

@Test func cancellingTerminatesChildProcess() async throws {
    let marker = "editday-sleep-\(Int.random(in: 100_000...999_999))"
    // `sleep` ignores extra args? It does not; use sh so a unique marker appears in the command line.
    let task = Task {
        try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep 30 # \(marker)"], logURL: nil)
    }
    try await Task.sleep(for: .milliseconds(500))
    let start = ContinuousClock.now
    task.cancel()
    let status = try await task.value
    #expect(ContinuousClock.now - start < .seconds(2))
    #expect(status != 0)
    // The shell was terminated; give the OS a moment, then ensure no process with our marker remains running.
    try await Task.sleep(for: .milliseconds(300))
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    ps.arguments = ["-f", marker]
    ps.standardOutput = FileHandle.nullDevice
    try ps.run(); ps.waitUntilExit()
    #expect(ps.terminationStatus != 0)
}
