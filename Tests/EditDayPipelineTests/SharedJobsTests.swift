import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

@Suite struct SharedJobsTests {
    private struct Failed: Error, Equatable { var cancelled = false }
    /// Work that goes on until it is told to end or cancelled.
    private final class Work: Sendable {
        let started = Mutex(0), stopped = Mutex(0), open = Mutex(false)
        func run() async -> Result<Int, Failed> {
            started.withLock { $0 += 1 }
            while !open.withLock({ $0 }) {
                if Task.isCancelled { stopped.withLock { $0 += 1 }; return .failure(Failed()) }
                try? await Task.sleep(for: .milliseconds(2))
            }
            return .success(7)
        }
    }

    private let url = URL(fileURLWithPath: "/tmp/shared")

    private func wait(_ test: () -> Bool) async throws {
        for _ in 0..<2000 where !test() { try await Task.sleep(for: .milliseconds(2)) }
        #expect(test())
    }

    @Test(.timeLimit(.minutes(1))) func whoGivesUpIsLetGoWhileTheOthersGetTheResult() async throws {
        let jobs = SharedJobs<Int, Failed>(), work = Work(), url = url
        let one = Task { try await jobs.run(url, cancelled: Failed(cancelled: true), progress: nil) { _ in await work.run() } }
        let two = Task { try await jobs.run(url, cancelled: Failed(cancelled: true), progress: nil) { _ in await work.run() } }
        try await wait { work.started.withLock { $0 } == 1 }
        try await Task.sleep(for: .milliseconds(30))
        one.cancel()
        // Answers although the work has not ended.
        await #expect(throws: Failed(cancelled: true)) { try await one.value }
        #expect(work.stopped.withLock { $0 } == 0)
        work.open.withLock { $0 = true }
        #expect(try await two.value == 7 && work.started.withLock { $0 } == 1)
    }

    @Test(.timeLimit(.minutes(1))) func theWorkStopsWhenNobodyWaits() async throws {
        let jobs = SharedJobs<Int, Failed>(), work = Work(), url = url
        let one = Task { try await jobs.run(url, cancelled: Failed(cancelled: true), progress: nil) { _ in await work.run() } }
        try await wait { work.started.withLock { $0 } == 1 }
        one.cancel()
        await #expect(throws: Failed(cancelled: true)) { try await one.value }
        try await wait { work.stopped.withLock { $0 } == 1 }
        work.open.withLock { $0 = true }
        #expect(try await jobs.run(url, cancelled: Failed(), progress: nil) { _ in await work.run() } == 7)
    }
}
