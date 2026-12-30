import EditDayCore
import Foundation

/// An archived project: one zip in `<projectsDir>/Archived Projects/`.
public struct ArchivedProject: Sendable, Equatable, Identifiable {
    public var id: String { file.path }
    public var title: String
    public var file: URL
    public var bytes: Int64
    public var archived: Date
}

public enum ProjectArchives {
    static let folder = "Archived Projects"

    static func directory(_ root: URL) -> URL { root.appendingPathComponent(folder, isDirectory: true) }

    /// Newest first.
    public static func list(paths: EditDayPaths, projectsDir: URL? = nil) throws(PipelineError) -> [ArchivedProject] {
        let root = try ImportFiles.projectsRoot(projectsDir, paths: paths)
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory(root), includingPropertiesForKeys: Array(keys),
                                                                  options: .skipsHiddenFiles)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "zip" }.map { file in
            let values = try? file.resourceValues(forKeys: keys)
            // Finder shows a `:` in a file name as `/`, as in the title.
            return ArchivedProject(title: file.deletingPathExtension().lastPathComponent.replacingOccurrences(of: ":", with: "/"),
                                   file: file, bytes: Int64(values?.fileSize ?? 0), archived: values?.contentModificationDate ?? .distantPast)
        }.sorted { ($0.archived, $0.file.path) > ($1.archived, $1.file.path) }
    }

    /// A private working folder beside the archives. Those a crash left behind go after a day.
    static func makeStage(_ root: URL) throws(PipelineError) -> URL {
        let fm = FileManager.default, parent = directory(root), prefix = ".working-"
        do {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            for old in try fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.contentModificationDateKey])
            where old.lastPathComponent.hasPrefix(prefix) {
                let changed = try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                if let changed, changed < Date().addingTimeInterval(-86_400) { try? fm.removeItem(at: old) }
            }
            let stage = parent.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: stage, withIntermediateDirectories: false)
            return stage
        } catch { throw .user("cannot write to \(parent.path): \(error.localizedDescription)") }
    }

    /// Runs a macOS tool; anything but success is an error with `problem`. The locale is set because an app has none, and
    /// `tar` would then refuse names that are not ASCII.
    @discardableResult
    static func run(_ tool: String, _ arguments: [String], problem: String) async throws -> String {
        let output = Collected()
        let status = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/env"), arguments: ["LC_ALL=en_US.UTF-8", tool] + arguments,
                                                 logURL: nil) { output.append($0) }
        try Task.checkCancellation()
        guard status == 0 else { throw PipelineError.user("\(problem): \(output.text.suffix(300))") }
        return output.text
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ more: Data) { lock.withLock { data.append(more) } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }
}
