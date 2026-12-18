import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct PrecisionWaveformTests {
    @Test func sourcePeaksAndNoAudio() async throws {
        let fixtures = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("EditDayMediaTests/Fixtures")
        let tone = await LinkedWaveform.decode(fixtures.appendingPathComponent("rotated.mp4"))
        #expect(abs(tone.count - LinkedWaveform.rate) <= 6)
        #expect((tone.max() ?? 0) > 10)
        let silent = await LinkedWaveform.decode(fixtures.appendingPathComponent("alpha64.mov"))
        #expect(silent.isEmpty)
    }
}
