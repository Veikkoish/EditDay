import EditDayCore
import EditDayGraphics
import Foundation

public struct BlenderStillSummary: Codable, Sendable, Equatable {
    public var path: String
    public var labels: [String]
    public var lines: [String]
}

extension BlenderShots {
    public enum StillKind: String, Sendable, CaseIterable {
        /// The model from nine sides, and from the file's cameras.
        case angles
        /// One view under several lights.
        case light
        /// Just the view the settings describe; for a shot, its start, middle and end.
        case view
    }

    /// Stills for choosing camera and light before anything is rendered as video: one labelled sheet in `derived/blender/`.
    public func still(_ request: AddRequest, kind: StillKind, progress: Progress? = nil) async throws(PipelineError) -> BlenderStillSummary {
        let began = ContinuousClock.now
        let blend = try locate(request.file), format = try loadProject().format
        let seconds = switch request.placement { case .library(let s), .time(_, let s), .word(_, let s): s; case .words: 5.0 }
        var recipe = BlenderRecipe(blend: portable(blend), copy: try request.copy.map { (p) throws(PipelineError) in try existing(p) }, scene: request.scene,
                                   subject: request.subject, shot: request.shot, values: try BlenderShotSettings.applying(request.settings, to: [:], shot: request.shot),
                                   script: try request.script.map { (p) throws(PipelineError) in try existing(p) }, duration: seconds, look: request.look,
                                   background: request.background, samples: BlenderQuality.draft.samples, step: 1)
        if kind != .view { recipe.shot = "orbit"; recipe.script = nil }
        let ready = recipe
        let folder = workspace.frames.appendingPathComponent("still-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (setup, result) = try await workspace.alone(waiting: { progress?(.waiting, 0) }) { () async throws(PipelineError) -> (Setup, JSONValue) in
            progress?(.reading, 0)
            let setup = try await self.setup(ready, quality: .draft, format: format)
            let cameras = kind == .angles ? try await workspace.inspect(try rendered(ready).0).scenes.first { ready.scene == nil ? $0.active : $0.name == ready.scene }?.cameras ?? [] : []
            var job = setup.job
            job["frames"] = .string(folder.path)
            job["first"] = .int(0)
            job["last"] = .int(Int64(setup.total))
            switch kind {
            case .angles: job["views"] = .array(Self.angles(cameras: cameras))
            case .light:
                job["views"] = .array([.object(["name": .string("view")])])
                job["lightOptions"] = .bool(true)
            case .view: job["step"] = .int(Int64(max(1, (setup.total - 1) / 2)))
            }
            progress?(.rendering, 0)
            return (setup, try await workspace.run(.shot, blend: setup.copy.file, job: job))
        }
        var labels = (result["names"]?.arrayValue ?? []).compactMap(\.stringValue)
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".png") }.sorted()
        if labels.isEmpty {
            let offset = result["offset"]?.doubleValue ?? 0
            labels = files.map { name in Format.number((Double(name.dropFirst(2).dropLast(4)) ?? 0) - offset, 0) }
                .map { "\(Format.number((Double($0) ?? 0) / setup.fps, 1)) s" }
        }
        guard !files.isEmpty, files.count == labels.count else { throw .blender(.frames("no stills were written")) }
        let relative = "derived/blender/\(Self.slug(request.name ?? blend.deletingPathExtension().lastPathComponent))-\(kind.rawValue).png"
        let sheet = projectDir.appendingPathComponent(relative)
        do {
            try FileManager.default.createDirectory(at: sheet.deletingLastPathComponent(), withIntermediateDirectories: true)
            try BlenderSheet.write(zip(files, labels).map { (folder.appendingPathComponent($0), $1) }, to: sheet)
        } catch let error as BlenderError { throw .blender(error) } catch { throw .user("cannot write \(relative): \(error.localizedDescription)") }
        let notes = setup.copy.notes + (result["notes"]?.arrayValue ?? []).compactMap(\.stringValue)
        return BlenderStillSummary(path: sheet.path, labels: labels,
                                   lines: ["\(counted(files.count, "still")) in \(Format.number(Self.seconds(since: began), 1)) s: \(sheet.path)", "model: \(blend.path)"]
                                       + notes.map { "note: \($0)" })
    }

    /// The labels say what to pass on: `azimuth=35 height=18`, or `camera=…`.
    static func angles(cameras: [String]) -> [JSONValue] {
        let views: [(String, Double, Double)] = [
            ("front", 0, 8), ("right three-quarter", 35, 18), ("left three-quarter", -35, 18), ("low hero", -30, 3), ("right", 90, 8),
            ("back three-quarter", 145, 18), ("above front", 0, 40), ("above", 25, 62),
        ]
        return views.map { name, azimuth, height in
            .object(["name": .string("azimuth=\(Int(azimuth)) height=\(Int(height))"), "azimuth": .number(azimuth), "height": .number(height)])
        } + cameras.prefix(4).map { .object(["name": .string("camera=\($0)"), "camera": .string($0)]) }
    }
}
