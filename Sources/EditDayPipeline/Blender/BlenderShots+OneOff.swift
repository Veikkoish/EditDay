import EditDayCore
import EditDayGraphics
import Foundation

public struct BlenderBuildResult: Codable, Sendable, Equatable {
    /// Project-relative.
    public var blend: String
    public var script: String
    public var lines: [String]
}

/// One-off models that explain something: `<project>/blender/<name>.blend`, with the script that builds it beside it.
/// They are ordinary Blender files the user may change, so a build never replaces a file it did not leave that way itself.
extension BlenderShots {
    public static let oneOffs = "blender"

    /// What the last build left behind; anything else in the file is someone's later work.
    struct BuildRecord: Codable, Equatable {
        var blend: String
        var script: String
    }

    public struct BuildRequest: Sendable {
        public var name: String
        public var script: String
        /// Seconds the scene's animation should last.
        public var duration: Double
        public init(name: String, script: String, duration: Double) { self.name = name; self.script = script; self.duration = duration }
    }

    /// Builds a one-off from an empty scene, or builds it again after its script changed.
    public func make(_ request: BuildRequest, progress: Progress? = nil) async throws(PipelineError) -> BlenderBuildResult {
        let slug = Self.slug(request.name), folder = projectDir.appendingPathComponent(Self.oneOffs, isDirectory: true)
        let blend = folder.appendingPathComponent("\(slug).blend"), kept = folder.appendingPathComponent("\(slug).py")
        let record = folder.appendingPathComponent("\(slug).build.json")
        let script = url(try existing(request.script))
        return try await workspace.alone(waiting: { progress?(.waiting, 0) }) { () async throws(PipelineError) in
            let before = try stamp(blend)
            let built = (try? Data(contentsOf: record)).flatMap { try? JSONDecoder().decode(BuildRecord.self, from: $0) }
            if before != nil {
                guard built?.blend == before else {
                    throw .user("\(Self.oneOffs)/\(slug).blend was changed after it was built, and building again would lose that; "
                        + "change the file itself: eday blender edit \(slug) --script <changes.py>")
                }
            }
            if script.standardizedFileURL != kept.standardizedFileURL, let mine = try stamp(kept), mine != built?.script, mine != (try workspace.contentHash(script)) {
                throw .user("\(Self.oneOffs)/\(slug).py was changed after the last build, and another script would replace it; "
                    + "put the changes in that file and pass it as --script, or build under another name")
            }
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
                throw .user("cannot create \(folder.path): \(error.localizedDescription)")
            }
            let source: Data
            do { source = try Data(contentsOf: script) } catch { throw .user("cannot read \(script.path): \(error.localizedDescription)") }
            let result = try await run(script, on: nil, to: blend, duration: request.duration)
            do {
                if script.standardizedFileURL != kept.standardizedFileURL { try source.write(to: kept, options: .atomic) }
                let now = BuildRecord(blend: try workspace.contentHash(blend), script: try workspace.contentHash(kept))
                try JSONEncoder().encode(now).write(to: record, options: .atomic)
            } catch { throw .user("built \(slug).blend, but its script could not be kept: \(error)") }
            return BlenderBuildResult(blend: portable(blend), script: portable(kept),
                                      lines: ["\(before == nil ? "built" : "rebuilt") \(portable(blend)) (\(Self.describe(result)))", "script: \(portable(kept))"])
        }
    }

    /// Runs a script on a one-off as it is now, the user's own changes included. From then on the file is the truth, not its build script.
    public func edit(_ file: String, script: String, duration: Double, progress: Progress? = nil) async throws(PipelineError) -> BlenderBuildResult {
        let blend = try locate(file), script = url(try existing(script))
        guard portable(blend).hasPrefix(Self.oneOffs + "/") else {
            throw .user("\(blend.lastPathComponent) is not one of this project's one-offs (\(Self.oneOffs)/); original models are never changed")
        }
        return try await workspace.alone(waiting: { progress?(.waiting, 0) }) { () async throws(PipelineError) in
            let result = try await run(script, on: blend, to: blend, duration: duration)
            return BlenderBuildResult(blend: portable(blend), script: portable(script),
                                      lines: ["changed \(portable(blend)) (\(Self.describe(result))); the file before is \(blend.lastPathComponent)1"])
        }
    }

    private func stamp(_ file: URL) throws(PipelineError) -> String? {
        FileManager.default.fileExists(atPath: file.path) ? try workspace.contentHash(file) : nil
    }

    private func run(_ script: URL, on blend: URL?, to output: URL, duration: Double) async throws(PipelineError) -> JSONValue {
        guard duration.isFinite, duration > 0, duration <= 120 else { throw .user("a shot is up to 120 seconds long") }
        let format = try loadProject().format, size = blend.map(BlenderWorkspace.size) ?? 20_000_000
        try workspace.checkSpace(for: 2 * size, what: "the model")
        return try await workspace.run(.build, blend: blend, job: [
            "new": .bool(blend == nil), "output": .string(output.path), "script": .string(script.path), "fps": .number(format.fps),
            "total": .int(Int64((duration * format.fps).rounded(.up))), "width": .int(Int64(format.width)), "height": .int(Int64(format.height)),
        ])
    }

    private static func describe(_ result: JSONValue) -> String {
        let n = { (key: String) in Int(result[key]?.doubleValue ?? 0) }
        let camera = result["camera"]?.stringValue.map { ", camera \($0)" } ?? ", no camera"
        return "\(n("objects")) objects, \(n("polygons")) polygons, frames \(n("frameStart"))–\(n("frameEnd"))\(camera)"
    }
}
