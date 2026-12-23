import EditDayCore
import Testing

@Suite struct SkipPreviewTests {
    /// Plays at 30 checks a second and returns what was heard.
    private func played(_ preview: SkipPreview) -> [ClosedRange<Double>] {
        var preview = preview, time = preview.start, from = time, heard: [ClosedRange<Double>] = []
        for _ in 0..<1000 {
            switch preview.step(at: time, interval: 1.0 / 30) {
            case .play: time += 1.0 / 30
            // A seek can land a hair early.
            case .jump(let to): heard.append(from...time); time = to - 1e-5; from = time
            case .stop: return heard + [from...time]
            }
        }
        return []
    }

    @Test func playsAroundTheSkippedPart() throws {
        let heard = played(try #require(SkipPreview(skipping: 5...6.5, duration: 20)))
        #expect(heard.count == 2)
        #expect(abs(heard[0].lowerBound - 4) < 0.02 && abs(heard[0].upperBound - 5) < 0.02)
        #expect(abs(heard[1].lowerBound - 6.5) < 0.02 && abs(heard[1].upperBound - 7.5) < 0.02)
    }

    @Test func staysInsideTheVideo() throws {
        let first = played(try #require(SkipPreview(skipping: 0...0.4, duration: 20)))
        #expect(first.count == 2 && first[0] == 0...0 && abs(first[1].upperBound - 1.4) < 0.02)
        let last = played(try #require(SkipPreview(skipping: 19...20, duration: 20)))
        #expect(last.count == 1 && abs(last[0].upperBound - 19) < 0.02)
        #expect(SkipPreview(skipping: 21...22, duration: 20) == nil && SkipPreview(skipping: 3...3, duration: 20) == nil)
        #expect(SkipPreview(skipping: 1...2, duration: .nan) == nil)
    }
}
