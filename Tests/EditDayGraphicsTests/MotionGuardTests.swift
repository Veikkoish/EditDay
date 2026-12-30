import EditDayCore
import Foundation
import Testing
@testable import EditDayGraphics

/// Loop guard (phase 10 S7): a page that never finishes is aborted by the frame cap or the wall budget, with a typed
/// error and no partial file. Plus the `text-card` schema.
@Suite(.serialized, .timeLimit(.minutes(2))) @MainActor
struct MotionGuardTests {
    /// 600 s of 30 fps: the longest piece the renderer accepts, standing in for a page that never says "done".
    static func endless(_ page: URL) -> MotionSpec {
        MotionSpec(htmlPath: page.path, values: .object([:]), cues: [:],
                   safeBox: NormalizedRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25), backdrop: .none,
                   width: 128, height: 256, fps: 30, duration: 600)
    }

    @Test func frameCapRefusesAnEndlessPieceBeforeLoading() async throws {
        let dir = try MotionRendererTests.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = try MotionRendererTests.page(dir, render: "")
        let out = dir.appendingPathComponent("piece.mov")
        let error = await #expect(throws: MotionError.self) {
            _ = try await WebKitMotionRenderer(maxFrames: 100).render(Self.endless(page), to: out, progress: nil)
        }
        if case .limit? = error {} else { Issue.record("expected .limit, got \(String(describing: error))") }
        #expect(try MotionRendererTests.leftovers(dir).isEmpty)
    }

    @Test func wallBudgetAbortsAPageThatNeverFinishes() async throws {
        let dir = try MotionRendererTests.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Every frame burns some CPU, so 18 000 of them would take minutes.
        let page = try MotionRendererTests.page(dir, render: "let x = 0; for (let i = 0; i < 4e6; i++) x += Math.sqrt(i); window.sink = x;")
        let out = dir.appendingPathComponent("piece.mov")
        let began = Date()
        let error = await #expect(throws: MotionError.self) {
            _ = try await WebKitMotionRenderer(maxWall: .seconds(2)).render(Self.endless(page), to: out, progress: nil)
        }
        if case .limit? = error {} else { Issue.record("expected .limit, got \(String(describing: error))") }
        #expect(Date().timeIntervalSince(began) < 30, "aborted within the budget, not after the whole piece")
        #expect(try MotionRendererTests.leftovers(dir).isEmpty)
    }

    @Test func textCardSchemaDecodes() throws {
        let url = try #require(MotionRenderers.templatesDirectory).appendingPathComponent("text-card.params.schema.json")
        let schema = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url))
        let props = try #require(schema["properties"]?.objectValue)
        #expect(Set(props.keys) == ["text", "size", "width", "align", "position", "color", "font", "box", "boxColor", "boxOpacity", "boxRadius",
                                    "boxPadding", "outlineWidth", "outlineColor"])
        #expect(props["box"]?["type"]?.stringValue == "boolean" && props["size"]?["type"]?.stringValue == "number")
        #expect(props["position"]?["enum"] == .array([.string("top"), .string("center"), .string("lower-third")]))
        #expect(props["font"]?["enum"] == .array([.string("rounded"), .string("sans"), .string("serif"), .string("mono")]))
        #expect(schema["additionalProperties"] == .bool(false))
        #expect(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent("text-card.html").path))
    }
}
