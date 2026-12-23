import Foundation
import Synchronization
import Testing
@testable import EditDayMedia

@Suite struct BlockingIOTests {
    final class Count: Sendable {
        private let state = Mutex((now: 0, most: 0))
        var most: Int { state.withLock { $0.most } }
        func enter() { state.withLock { $0.now += 1; $0.most = max($0.most, $0.now) } }
        func leave() { state.withLock { $0.now -= 1 } }
    }

    /// With every thread the system gives out waiting in a read, AVFoundation had none left to deliver to them, and nothing moved again.
    @Test func manyReadsLeaveThreadsForTheSystem() async {
        let running = Count()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<80 {
                group.addTask {
                    await BlockingIO.run { _ in
                        running.enter()
                        usleep(5_000)
                        running.leave()
                    }
                }
            }
        }
        #expect((2...16).contains(running.most), "\(running.most) at once")
    }
}
