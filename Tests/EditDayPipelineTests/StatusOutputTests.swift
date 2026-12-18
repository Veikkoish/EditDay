import EditDayCore
import Testing
@testable import EditDayPipeline

struct StatusOutputTests {
    @Test func manySourcesKeepHumanOutputCompactAndJSONComplete() throws {
        let f = try SessionFixture()
        try f.store.mutate(command: "many-sources") { p in
            for i in 0..<40 {
                p.sources.append(Source(id: "s\(i)", mediaId: "s\(i)", path: "missing\(i).mov", role: .broll, duration: 1))
            }
            return "sources"
        }
        let report = try Status().run(projectDir: f.dir)
        #expect(report.humanLines.count <= 30)
        #expect(report.humanLines.last?.contains("--json") == true)
        #expect(report.sources.count == 41)
    }
}
