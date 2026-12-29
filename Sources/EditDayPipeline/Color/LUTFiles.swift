import CryptoKit
import EditDayCore
import Foundation
import Synchronization

/// `.cube` files in a project, and beside saved looks: `assets/luts/<hash>.cube` under either folder, so a grade can move
/// between them with its files and names them the same way.
public enum LUTFiles {
    public static let folder = "assets/luts"

    /// Copies a LUT from anywhere into `root` and returns it at `amount`. Nothing is written when it cannot be read.
    public static func bring(_ file: URL, into root: URL, amount: Double = 1) throws(PipelineError) -> (applied: AppliedLUT, table: ColorLUT) {
        let title = file.lastPathComponent
        let (data, table) = try read(file)
        let path = "\(folder)/\(table.id).cube"
        try write(data, to: path, in: root)
        return (AppliedLUT(name: Cutaway.cleanName(file.deletingPathExtension().lastPathComponent) ?? title, file: path, amount: amount), table)
    }

    /// Copies the LUTs of `grade` that `other` does not have from `root` to it.
    static func carry(_ grade: ColorAdjust, from root: URL, to other: URL) throws(PipelineError) {
        for lut in grade.allLUTs {
            let there = other.appendingPathComponent(lut.file)
            if FileManager.default.fileExists(atPath: there.path) { continue }
            if let problem = problem(lut, in: root) { throw .user(problem) }
            // Under its own name again, whatever the file it came from says.
            let (data, _) = try read(root.appendingPathComponent(lut.file))
            try write(data, to: lut.file, in: other)
        }
    }

    /// The tables of `luts`; those that cannot be read are left out.
    public static func load(_ luts: [AppliedLUT], in root: URL) -> LUTSet {
        var out: LUTSet = [:]
        for file in Set(luts.map(\.file)) where !RenderInputs.isOutside(asset: file, projectDir: root) {
            out[file] = try? read(root.appendingPathComponent(file)).table
        }
        return out
    }

    /// Why a LUT does not show, in a sentence; nil when it does.
    static func problem(_ lut: AppliedLUT, in root: URL) -> String? {
        let url = root.appendingPathComponent(lut.file)
        if lut.file.isEmpty || !FileManager.default.fileExists(atPath: url.path) { return "The LUT \(lut.name) is missing, so its colors do not show. Import it again." }
        if RenderInputs.isOutside(asset: lut.file, projectDir: root) { return "The LUT \(lut.name) is outside the project, so its colors do not show. Import it again." }
        do throws(PipelineError) { _ = try read(url); return nil } catch { return "The LUT \(lut.name) cannot be read, so its colors do not show. Import it again." }
    }

    /// The same for every LUT of a project, each once.
    static func problems(_ project: Project, projectDir: URL) -> [String] {
        var seen = Set<String>()
        return project.allLUTs.filter { seen.insert($0.file).inserted }.compactMap { problem($0, in: projectDir) }
    }

    // MARK: - Files

    /// Read again only when the file changed: every edit asks for it, and a large one takes a while.
    private struct Stamp: Equatable { let path: String, size: Int, changed: Date }
    private static let recent = Mutex<[(Stamp, ColorLUT)]>([])

    private static func read(_ file: URL) throws(PipelineError) -> (data: Data, table: ColorLUT) {
        let url = file.resolvingSymlinksInPath(), name = file.lastPathComponent
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]) else {
            throw .user("There is no file \(name).")
        }
        // Not a folder, and not a pipe that never ends.
        guard values.isRegularFile == true, let size = values.fileSize else { throw .user("\(name) is not a .cube file.") }
        guard size <= CubeFile.maxBytes else { throw .user("\(name) cannot be used: the file is larger than \(CubeFile.maxBytes >> 20) MB.") }
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw .user("Could not read \(name): \(error.localizedDescription)") }
        let stamp = Stamp(path: url.path, size: size, changed: values.contentModificationDate ?? .distantPast)
        if let known = recent.withLock({ all in all.first { $0.0 == stamp }?.1 }) { return (data, known) }
        let id = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        let table: ColorLUT
        do throws(CubeFile.Problem) { table = try CubeFile.parse(data, id: id) } catch { throw .user("\(name) cannot be used: \(error.message).") }
        recent.withLock { all in
            all.removeAll { $0.0.path == stamp.path }
            all.append((stamp, table))
            if all.count > 12 { all.removeFirst() }
        }
        return (data, table)
    }

    private static func write(_ data: Data, to path: String, in root: URL) throws(PipelineError) {
        // The path can come from a project someone else made.
        guard path.hasPrefix(folder + "/"), !path.split(separator: "/").contains("..") else { throw .user("A LUT has to be in \(folder).") }
        let target = root.appendingPathComponent(path)
        if FileManager.default.fileExists(atPath: target.path), (try? read(target)) != nil { return }
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !RenderInputs.isOutside(asset: folder, projectDir: root) else { throw CocoaError(.fileWriteNoPermission) }
            try data.write(to: target, options: .atomic)
        } catch { throw .user("Could not copy the LUT: \(error.localizedDescription)") }
    }
}

extension LookLibrary {
    /// A look ready for the project at `dir`: its LUTs are copied there first.
    public func applied(_ look: ColorLook, amount: Double = 1, to dir: URL) throws(PipelineError) -> AppliedLook {
        try LUTFiles.carry(look.grade, from: folder, to: dir)
        return look.applied(amount: amount)
    }

    /// Tables of the LUTs in `looks`.
    public func luts(of looks: [ColorLook]) -> LUTSet { LUTFiles.load(looks.flatMap(\.grade.allLUTs), in: folder) }
}

extension AgentEdits {
    /// Puts the LUT in `file` on targets, or takes it off with nil. The rest of their grade stays.
    public func applyLUT(_ file: URL?, _ names: [String], amount: Double?) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open(), targets = try Self.targets(names, in: opened.content)
        let lut = try file.map { file throws(PipelineError) in try LUTFiles.bring(file, into: projectDir, amount: amount ?? 1).applied }
        return try await regrade(opened, targets, note: lut.map { "LUT \($0.name)" } ?? "LUT removed") { _, old in
            var grade = old
            grade.lut = lut
            return grade
        }
    }
}
