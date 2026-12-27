import EditDayCore
import EditDayGraphics
import Foundation

public struct BlenderFrame: Codable, Sendable, Equatable {
    public var path: String
    /// The moment shown, in seconds of the whole shot.
    public var time: Double
    public var width: Int
    public var height: Int
    public var samples: Int
    /// How long it took, seconds.
    public var seconds: Double
    public var notes: [String]

    public var lines: [String] {
        ["frame at \(Format.number(time, 2)) s, \(width)x\(height), \(samples) samples, in \(Format.number(seconds, 1)) s: \(path)"] + notes.map { "note: \($0)" }
    }
}

extension BlenderShots {
    /// One frame of a shot that is in the project, with `request` applied, as a picture in `derived/blender/`: for judging
    /// light, materials and samples before a whole render. Changes nothing in the project. Without a quality it is the
    /// final one. `time` counts from the start of the whole shot and is kept inside it.
    public func frame(_ request: RenderRequest, at time: Double, progress: Progress? = nil) async throws(PipelineError) -> BlenderFrame {
        guard time.isFinite else { throw .user("the time must be a number") }
        let began = ContinuousClock.now
        var request = request
        request.quality = request.quality ?? "final"
        let change = try await change(request, atVersion: nil)
        let format = change.opened.project.format, recipe = change.recipe
        let folder = workspace.frames.appendingPathComponent("frame-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (setup, number, result) = try await workspace.alone(waiting: { progress?(.waiting, 0) }) { () async throws(PipelineError) -> (Setup, Int, JSONValue) in
            progress?(.reading, 0)
            let setup = try await self.setup(recipe, quality: change.quality, format: format)
            let number = min(setup.total - 1, max(0, Int((min(max(0, time), recipe.duration) * setup.fps).rounded(.down))))
            var job = setup.job
            job["frames"] = .string(folder.path)
            job["first"] = .int(Int64(number))
            job["last"] = .int(Int64(number + 1))
            job["step"] = .int(1)
            progress?(.rendering, 0)
            return (setup, number, try await workspace.run(.shot, blend: setup.copy.file, job: job))
        }
        let fm = FileManager.default
        guard let made = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).first(where: { $0.pathExtension == "png" }) else {
            throw .blender(.frames("no frame was written"))
        }
        let relative = "derived/blender/\(Self.slug(Self.name(of: change.old)))-frame.png", file = projectDir.appendingPathComponent(relative)
        do {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contentsOf: made).write(to: file, options: .atomic)
        } catch { throw .user("cannot write \(relative): \(error.localizedDescription)") }
        let notes = setup.copy.notes + (result["notes"]?.arrayValue ?? []).compactMap(\.stringValue)
        return BlenderFrame(path: file.path, time: Double(number) / setup.fps, width: setup.size.width, height: setup.size.height,
                            samples: recipe.samples, seconds: Self.seconds(since: began), notes: notes)
    }

    /// The moment of the shot that the clip `id` shows at `output` timeline seconds; nil when it is not on show then.
    public static func shotTime(of id: String, at output: Double, project: Project, timeline: RenderTimeline) -> Double? {
        guard let clip = timeline.cutaways.first(where: { $0.id == id }), clip.outputStart <= output, output < clip.outputEnd,
              let cutaway = project.cutaways.first(where: { $0.id == id }),
              let source = project.sources.first(where: { $0.path == cutaway.asset }), let recipe = source.blender else { return nil }
        let file = BlenderUse.position(cutaway) + (output - clip.outputStart)
        // A clip longer than its file starts over.
        return recipe.start + (source.duration > 0 ? file.truncatingRemainder(dividingBy: source.duration) : file)
    }
}
