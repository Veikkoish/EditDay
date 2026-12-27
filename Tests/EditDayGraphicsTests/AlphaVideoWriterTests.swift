import Foundation
import ObjectiveC
import Synchronization
import Testing
@testable import EditDayGraphics

/// Goes away together with the object it is attached to, and notes if that was on the main thread.
private final class Farewell: Sendable {
    static let onMain = Mutex(0)
    deinit { if Thread.isMainThread { Self.onMain.withLock { $0 += 1 } } }
}

private nonisolated(unsafe) var farewellKey: UInt8 = 0

@Suite @MainActor struct AlphaVideoWriterTests {
    /// Letting go of the encoder can wait for ever for the system's encoder service. On the main thread that froze the app.
    /// Whether it is let go in the background is not waited for: it may really never be.
    @Test func theEncoderIsNotLetGoOnTheMainThread() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("writer-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        for finished in [true, false] {
            func use() async throws {
                let writer = try AlphaVideoWriter(url: url, width: 64, height: 64, fps: 30)
                objc_setAssociatedObject(writer.input, &farewellKey, Farewell(), .OBJC_ASSOCIATION_RETAIN)
                for n in 0..<3 { try await writer.append(try writer.makeBuffer(), frame: n) }
                if finished { try await writer.finish() } else { writer.cancel() }
            }
            try await use()
            // One turn of the main thread, for what it releases at the end of one.
            try await Task.sleep(for: .milliseconds(50))
            #expect(Farewell.onMain.withLock { $0 } == 0, "finished: \(finished)")
        }
    }
}
