import Testing

/// Suites that write, read or draw video, or run web pages. Swift Testing starts every test of the package at the same moment; with
/// dozens of films being made at once the process has some 1,900 threads, macOS stops handing out samples and nothing moves again.
/// So only a few such suites run at a time. A suite waits before its tests begin, outside their time limits.
struct HeavyMedia: SuiteTrait, TestScoping {
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        await HeavyMediaGate.shared.enter()
        do { try await function() } catch {
            await HeavyMediaGate.shared.leave()
            throw error
        }
        await HeavyMediaGate.shared.leave()
    }
}

extension Trait where Self == HeavyMedia {
    static var heavyMedia: Self { HeavyMedia() }
}

private actor HeavyMediaGate {
    static let shared = HeavyMediaGate(places: 5)
    private var places: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(places: Int) { self.places = places }

    func enter() async {
        if places > 0 { places -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
    }

    /// The place goes straight to the one that waited longest.
    func leave() {
        if waiting.isEmpty { places += 1 } else { waiting.removeFirst().resume() }
    }
}
