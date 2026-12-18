import Foundation
import Testing
@testable import EditDayMedia

struct AudioAlignmentTests {
    @Test func findsBothOffsetDirectionsAcrossGainDifferences() throws {
        var seed: UInt64 = 1234567
        let reference = (0..<500).map { _ -> Double in
            seed = seed &* 6364136223846793005 &+ 1
            return Double(seed >> 40)
        }
        let recording = reference.dropFirst(37).map { 4 + 0.5 * $0 }
        #expect(try AudioAlignment.match(reference: reference, recording: recording) == 0.74)
        #expect(try AudioAlignment.match(reference: recording, recording: reference) == -0.74)
    }

    @Test func rejectsSilenceAndRepeatedPatterns() {
        let silence = Array(repeating: 0.0, count: 300)
        let loop = (0..<300).map { Double($0 % 12) }
        #expect(throws: AudioAlignment.Failure.self) { try AudioAlignment.match(reference: silence, recording: silence) }
        #expect(throws: AudioAlignment.Failure.self) { try AudioAlignment.match(reference: loop, recording: loop) }
    }
}
