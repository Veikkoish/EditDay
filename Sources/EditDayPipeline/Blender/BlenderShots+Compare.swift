import CoreGraphics
import EditDayCore
import EditDayGraphics
import Foundation

extension BlenderShots {
    /// Below this the two pictures are visibly different; the same picture rendered twice is at 45–60 dB.
    static let sameDecibels = 32.0

    /// Before a final: does the frozen working copy still look like the model? Checked once per version of the file and shot,
    /// on the first, middle and last frame. A difference is reported with a sheet to look at, not hidden.
    func compare(_ recipe: BlenderRecipe, format: EditDayCore.Format, name: String, notes: inout [String]) async throws(PipelineError) {
        var recipe = recipe
        (recipe.samples, recipe.step) = (BlenderQuality.draft.samples, 1)
        let setup = try await setup(recipe, quality: .draft, format: format)
        let key = try hash(setup, recipe: recipe, frames: 0..<setup.total)
        let done = setup.copy.file.deletingLastPathComponent().appendingPathComponent("compared-\(key)")
        guard !FileManager.default.fileExists(atPath: done.path) else { return }
        let folder = workspace.frames.appendingPathComponent("compare-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var job = setup.job
        job["first"] = .int(0)
        job["last"] = .int(Int64(setup.total))
        job["step"] = .int(Int64(max(1, (setup.total - 1) / 2)))
        let (original, _) = try rendered(recipe)
        var pictures: [[URL]] = []
        for (label, blend) in [("model", original), ("copy", setup.copy.file)] {
            let own = folder.appendingPathComponent(label, isDirectory: true)
            job["frames"] = .string(own.path)
            _ = try await workspace.run(.shot, blend: blend, job: job)
            pictures.append(((try? FileManager.default.contentsOfDirectory(atPath: own.path)) ?? []).filter { $0.hasSuffix(".png") }.sorted()
                .map { own.appendingPathComponent($0) })
        }
        guard pictures[0].count == pictures[1].count, !pictures[0].isEmpty else { throw .blender(.frames("the working copy could not be compared with the model")) }
        var worst = Double.infinity
        for (a, b) in zip(pictures[0], pictures[1]) {
            do throws(BlenderError) { worst = min(worst, try await BlenderCompare.decibels(a, b, width: setup.size.width, height: setup.size.height)) } catch {
                throw .blender(error)
            }
        }
        if worst < Self.sameDecibels {
            let relative = "derived/blender/\(Self.slug(name))-compare.png", sheet = projectDir.appendingPathComponent(relative)
            let labelled = zip(pictures[0], pictures[1]).flatMap { [($0, "model"), ($1, "render copy")] }
            try? FileManager.default.createDirectory(at: sheet.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try BlenderSheet.write(labelled, to: sheet) } catch { throw .user("cannot write \(relative): \(error)") }
            notes.append("\"\(name)\" looks different from its model where modifiers were frozen or edges smoothed (\(Format.number(worst, 0)) dB); look at \(relative)")
        }
        try? Data(Format.number(worst, 1).utf8).write(to: done)
    }
}
