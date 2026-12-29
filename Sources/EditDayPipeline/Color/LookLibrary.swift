import EditDayCore
import Foundation

/// The built-in looks and the user's own, one JSON file each in `$EDITDAY_HOME/looks/`.
public struct LookLibrary: Sendable {
    public let folder: URL
    public init(paths: EditDayPaths = EditDayPaths()) { folder = paths.home.appendingPathComponent("looks", isDirectory: true) }

    public var saved: [ColorLook] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { try? JSONDecoder().decode(ColorLook.self, from: Data(contentsOf: $0)) }
    }

    /// The user's first. A saved look replaces a built-in one of the same name.
    public var all: [ColorLook] {
        let mine = saved, names = Set(mine.map(\.id))
        return mine + ColorLook.builtIn.filter { !names.contains($0.id) }
    }

    public func look(named name: String) throws(PipelineError) -> ColorLook {
        let looks = all
        guard let look = ColorLook.named(name, in: looks) else {
            throw .user("No look \"\(name)\". Looks: \(looks.map(\.name).joined(separator: ", ")).")
        }
        return look
    }

    /// The user's own look that saving under `name` would replace.
    public func saved(named name: String) -> ColorLook? { ColorLook.named(name, in: saved) }

    /// Saves `grade` as a look of its own, with the LUTs it has in the project at `dir`. One the user already has is replaced only when asked to.
    @discardableResult
    public func save(name: String, note: String = "", grade: ColorAdjust, from dir: URL? = nil, replacing: Bool = false) throws(PipelineError) -> ColorLook {
        guard !ColorLook.slug(name).isEmpty else { throw .user("Give the look a name.") }
        guard ColorLook.slug(name) != "none" else { throw .user("\"None\" removes a look, so it cannot be the name of one.") }
        // Saved as seen: a look with changes on it, or at part strength, stays under the new one.
        var values = grade, bare = grade
        bare.look = nil
        if let look = grade.look {
            if look.isIdentity { values = bare } else if bare.isIdentity, look.amount == 1 { values = look.grade }
        }
        guard !values.isIdentity else { throw .user("There is no grade to save.") }
        if !replacing, let old = saved(named: name) { throw .user("You already have a look named \"\(old.name)\".") }
        let look = ColorLook(name: name.trimmingCharacters(in: .whitespacesAndNewlines), note: note, grade: values)
        if let dir { try LUTFiles.carry(values, from: dir, to: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(look).write(to: file(look), options: .atomic)
        } catch { throw .user("Could not save the look: \(error.localizedDescription)") }
        return look
    }

    public func remove(_ look: ColorLook) throws(PipelineError) {
        guard FileManager.default.fileExists(atPath: file(look).path) else { throw .user("\"\(look.name)\" is built in.") }
        do { try FileManager.default.removeItem(at: file(look)) } catch { throw .user("Could not remove the look: \(error.localizedDescription)") }
        // Projects have their own copy.
        let used = Set(saved.flatMap(\.grade.lutFiles))
        for path in look.grade.lutFiles where !used.contains(path) && path.hasPrefix(LUTFiles.folder + "/") && !RenderInputs.isOutside(asset: path, projectDir: folder) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(path))
        }
    }

    private func file(_ look: ColorLook) -> URL { folder.appendingPathComponent(look.id + ".json") }
}
