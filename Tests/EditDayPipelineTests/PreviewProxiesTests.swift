import EditDayPipeline
import Foundation
import Testing

@Suite struct PreviewProxiesTests {
    @Test func substitutionLeavesOriginalRenderInputsUntouched() async throws {
        let fixture = try SessionFixture()
        let media = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("EditDayMediaTests/Fixtures/rotated.mp4")
        let original = fixture.dir.appendingPathComponent("media/a.mp4")
        try FileManager.default.copyItem(at: media, to: original)
        let inputs = try RenderInputs.load(projectDir: fixture.dir)
        let source = try #require(inputs.project.sources.first)
        let proxies = PreviewProxies(projectDir: fixture.dir)
        #expect(proxies.sources(for: inputs)[source.id] == original)
        let proxy = try await proxies.generate(source, original: original)
        #expect(proxies.sources(for: inputs)[source.id] == proxy)
        #expect(inputs.sources[source.id] == original)
        #expect(try RenderInputs.load(projectDir: fixture.dir).sources[source.id] == original)
    }
}
