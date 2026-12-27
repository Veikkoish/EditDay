import Darwin
import Foundation
import Synchronization
import Testing
@testable import EditDayCore

@Test(.timeLimit(.minutes(2))) func cancellingTerminatesChildProcess() async throws {
    let (ids, started) = AsyncStream.makeStream(of: pid_t.self)
    // It sleeps far longer than a busy test process can keep this test waiting: with 30 s it could end by itself before the cancel.
    let task = Task {
        try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo $$; exec sleep 600"], logURL: nil) { data in
            if let id = pid_t(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) { started.yield(id) }
        }
    }
    var found: pid_t?
    for await id in ids { found = id; break }
    let id = try #require(found)
    #expect(kill(id, 0) == 0)
    task.cancel()
    let status = try await task.value
    #expect(status == SIGTERM)
    #expect(kill(id, 0) == -1, "still running")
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

/// How the tool ended says it all: a clock here would measure how busy the test process is.
@Test(.timeLimit(.minutes(2))) func aToolThatIgnoresTerminationIsKilled() async throws {
    let (ready, started) = AsyncStream.makeStream(of: Void.self)
    let task = Task {
        try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"),
                                    arguments: ["-c", "trap '' TERM; echo ready; while true; do sleep 0.2; done"], logURL: nil) { _ in started.yield() }
    }
    for await _ in ready { break }
    task.cancel()
    #expect(try await task.value == SIGKILL)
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
