import CoreGraphics
import EditDayCore
import EditDayGraphics
import Foundation

/// Draws a text card as it would look, without saving project.json or adding files to the project.
public enum TextCardPreview {
    /// What to draw for a card, and whether the project already has it rendered.
    public struct Draft: Sendable, Equatable {
        public var spec: MotionSpec
        /// The file name of the full render.
        public var asset: String
        public var isRendered: Bool
    }

    public static func draft(cutaway: Cutaway, params: JSONValue? = nil, inputs: RenderInputs, projectDir: URL) throws(PipelineError) -> Draft {
        var draft = cutaway
        draft.params = params ?? cutaway.params
        guard TextCard.isCard(draft) else { throw .user("Only text cards can be previewed here.") }
        let piece = try MotionPieces.resolve(draft, inputs: inputs, projectDir: projectDir, templates: MotionRenderers.templatesDirectory,
                                             backend: MotionRenderers.defaultBackend)
        return Draft(spec: piece.renderSpec, asset: piece.asset,
                     isRendered: FileManager.default.fileExists(atPath: projectDir.appendingPathComponent(piece.asset).path))
    }

    @MainActor
    public static func image(cutaway: Cutaway, params: JSONValue, inputs: RenderInputs, projectDir: URL,
                             with still: MotionStill) async throws(PipelineError) -> CGImage {
        let draft = try draft(cutaway: cutaway, params: params, inputs: inputs, projectDir: projectDir)
        do { return try await still.draw(draft.spec).image } catch { throw .motion(error) }
    }
}

extension TextCard {
    /// A new card whose text would be taller than the room for it gets a smaller size, once. After that its size is only what somebody sets.
    static func fitted(_ params: JSONValue, inputs: RenderInputs, projectDir: URL) async -> JSONValue {
        guard params["template"]?.stringValue == template, mayOverflow(params, inputs) else { return params }
        var card = Cutaway(id: "fit", start: .t(0), end: .t(2), kind: .motion, params: params)
        card.manualRange = 0...2
        card.motionRange = 0...2
        return await shrunk(card, inputs: inputs, projectDir: projectDir)
    }

    /// A guess on the safe side; only cards that are near the limit are measured.
    private static func mayOverflow(_ params: JSONValue, _ inputs: RenderInputs) -> Bool {
        let format = inputs.project.format, safe = safeBox(nil, inputs), short = Double(min(format.width, format.height))
        let size = (params["values"]?["size"]?.doubleValue ?? 96) * short / 1080
        let room = max(1, (params["values"]?["width"]?.doubleValue ?? 69) / 100 * Double(format.width))
        let lines = (params["values"]?["text"]?.stringValue ?? "").split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0.0) { $0 + max(1, (Double($1.count) * size * 0.8 / room).rounded(.up)) }
        return lines * size * 1.12 + size > safe.height * Double(format.height)
    }

    @MainActor
    private static func shrunk(_ card: Cutaway, inputs: RenderInputs, projectDir: URL) async -> JSONValue {
        let still = MotionStill(), room = safeBox(nil, inputs).height
        defer { still.close() }
        var card = card, params = card.params ?? .object([:])
        for _ in 0..<12 {
            guard let spec = try? TextCardPreview.draft(cutaway: card, inputs: inputs, projectDir: projectDir).spec,
                  let height = try? await still.draw(spec).text?.height, height > room + 1e-4 else { break }
            let size = params["values"]?["size"]?.doubleValue ?? 96
            guard size > 12 else { break }
            // Fewer letters on a line at a larger size: height goes about with the square.
            params = setting(params, "size", .number(max(12, (size * min(0.95, (room / height).squareRoot())).rounded(.down))))
            card.params = params
        }
        return params
    }
}
