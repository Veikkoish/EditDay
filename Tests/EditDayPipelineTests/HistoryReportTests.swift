import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct HistoryReportTests {
    @Test func timesAreShownOnTheUsersClock() throws {
        let helsinki = try #require(TimeZone(identifier: "Europe/Helsinki"))
        #expect(HistoryReport.clock("2026-12-22T22:37:21Z", in: helsinki) == "2026-12-23 00:37")
        #expect(HistoryReport.clock("2026-07-01T09:05:00Z", in: helsinki) == "2026-07-01 12:05")
        #expect(HistoryReport.clock("earlier") == "earlier")
    }
}
