import Foundation
import Synchronization
import Testing
@testable import EditDayCore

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

@Test func outputReachesBothTheLogAndTheReader() async throws {
    let log = FileManager.default.temporaryDirectory.appendingPathComponent("runner-\(UUID().uuidString).log")
    defer { try? FileManager.default.removeItem(at: log) }
    let seen = Mutex(Data())
    let status = try await ProcessRunner.run(
        URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo first >&2; sleep 0.1; echo last"], logURL: log
    ) { data in seen.withLock { $0.append(data) } }
    #expect(status == 0)
    #expect(String(decoding: seen.withLock { $0 }, as: UTF8.self) == "first\nlast\n")
    #expect(try String(contentsOf: log, encoding: .utf8).hasSuffix("first\nlast\n"))
}

@Test func aToolThatIgnoresTerminationIsKilled() async throws {
    let task = Task {
        try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"),
                                    arguments: ["-c", "trap '' TERM; while true; do sleep 0.2; done"], logURL: nil)
    }
    try await Task.sleep(for: .milliseconds(300))
    let start = ContinuousClock.now
    task.cancel()
    #expect(try await task.value != 0)
    #expect(ContinuousClock.now - start < .seconds(ProcessRunner.killDelay + 4))
}

@Test func aToolIsKnownWhileItRuns() async throws {
    let id = Mutex(pid_t(0)), known = Mutex(false)
    let status = try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep 0.1; echo $$; sleep 0.3"], logURL: nil) { data in
        guard let pid = pid_t(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        id.withLock { $0 = pid }
        known.withLock { $0 = RunningTools.contains(pid) }
    }
    #expect(status == 0)
    #expect(known.withLock { $0 })
    #expect(!RunningTools.contains(id.withLock { $0 }))
}
