import EditDayCore
import EditDayMedia
import Foundation

public struct ArchiveSummary: Sendable, Equatable {
    public var file: URL
    public var originalBytes: Int64
    public var archiveBytes: Int64
    /// Recordings made smaller, and those kept as recorded.
    public var compressed: Int
    public var untouched: Int
}

public enum ArchiveStep: Sendable { case compressing, packing, checking }

/// Packs a project into one checked zip with smaller footage, then moves the project folder to the Trash.
/// Everything happens on a copy; until the zip has been checked the project is only read. File names stay, so
/// `project.json` and every version in the history still fit.
public struct ArchiveProject: Sendable {
    public var paths: EditDayPaths
    var trash: @Sendable (URL) throws -> Void

    public init(paths: EditDayPaths) {
        self.init(paths: paths) { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    }

    init(paths: EditDayPaths, trash: @escaping @Sendable (URL) throws -> Void) {
        self.paths = paths
        self.trash = trash
    }

    public func run(directory: URL, expectedID: String, projectsDir: URL? = nil,
                    progress: (@Sendable (ArchiveStep, Double) -> Void)? = nil) async throws -> ArchiveSummary {
        let directory = directory.standardizedFileURL
        let store = ProjectStore(directory: directory)
        let project = try wrapStore { () throws(StoreError) in try store.load() }
        guard project.id == expectedID else { throw PipelineError.user("another project is in this folder now; nothing was archived") }
        guard let ffmpeg = ProcessRunner.locate("ffmpeg") else { throw PipelineError.toolMissing("ffmpeg") }
        let root = try ImportFiles.projectsRoot(projectsDir, paths: paths)
        let before = try ProjectTree.read(directory)
        let total = before.reduce(Int64(0)) { $0 + $1.size }

        let stage = try ProjectArchives.makeStage(root)
        defer { try? FileManager.default.removeItem(at: stage) }
        try checkSpace(total, stage: stage)
        let copy = stage.appendingPathComponent(directory.lastPathComponent, isDirectory: true)
        try ProjectTree.copy(before, to: copy)
        let footage = Self.footage(project, in: copy)
        let compressed = try await compress(footage, stage: stage, ffmpeg: ffmpeg) { progress?(.compressing, $0) }

        progress?(.packing, 0)
        let zip = stage.appendingPathComponent("archive.zip")
        try await ProjectArchives.run("/usr/bin/tar", ["--format", "zip", "--no-mac-metadata", "--no-xattrs", "-cf", zip.path,
                                                       "-C", stage.path, "./" + copy.lastPathComponent], problem: "cannot write the archive")
        progress?(.checking, 0)
        try await check(zip, holds: try ProjectTree.read(copy))
        try Task.checkCancellation()

        // The project must still be what was packed. Its lock keeps other writers out until the folder is gone.
        let lock = try wrapStore { () throws(StoreError) in try store.acquireExclusive() }
        defer { lock.release() }
        guard try ProjectTree.read(directory) == before else {
            throw PipelineError.user("the project changed while it was being archived; it was kept and no archive was made")
        }
        let file = try publish(zip, name: directory.lastPathComponent, root: root)
        do { try trash(directory) } catch {
            throw PipelineError.user("The archive is ready in \(file.path), but the project could not be moved to the Trash: \(error.localizedDescription)")
        }
        try wrapStore { () throws(StoreError) in try ActiveProject.forget(directory, paths: paths) }
        let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return ArchiveSummary(file: file, originalBytes: total, archiveBytes: Int64(bytes), compressed: compressed,
                              untouched: footage.count - compressed)
    }

    /// The project's own recordings. Blender shots, reversed clips and assets stay as they are.
    static func footage(_ project: Project, in copy: URL) -> [URL] {
        let names = Set(project.sources.filter { $0.blender == nil }.map(\.path))
        return names.filter { $0.split(separator: "/").count == 2 && $0.hasPrefix("media/") && !$0.contains("..") }.sorted()
            .map { copy.appendingPathComponent($0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func compress(_ files: [URL], stage: URL, ffmpeg: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> Int {
        let sizes = files.map { Double((try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        let all = max(1, sizes.reduce(0, +))
        var done = 0.0, count = 0
        // One at a time: the Mac has one video encoder to share, and it may be in use.
        for (file, size) in zip(files, sizes) {
            try Task.checkCancellation()
            let start = done
            let smaller = stage.appendingPathComponent("smaller." + file.pathExtension)
            if await FootageCompressor.compress(file, to: smaller, ffmpeg: ffmpeg, progress: { progress((start + $0 * size) / all) }) {
                let fm = FileManager.default
                let dates = try fm.attributesOfItem(atPath: file.path).filter { [.creationDate, .modificationDate].contains($0.key) }
                try fm.removeItem(at: file)
                try fm.moveItem(at: smaller, to: file)
                try fm.setAttributes(dates, ofItemAtPath: file.path)
                count += 1
            }
            done += size
            progress(done / all)
        }
        try Task.checkCancellation()
        return count
    }

    /// Every byte is read back against its checksum, and nothing may be missing.
    private func check(_ zip: URL, holds files: [ProjectTree.Entry]) async throws {
        try await ProjectArchives.run("/usr/bin/unzip", ["-tqq", zip.path], problem: "the archive is damaged; the project was kept")
        let totals = try await ProjectArchives.run("/usr/bin/unzip", ["-Zt", zip.path], problem: "the archive cannot be read; the project was kept")
        let numbers = totals.split(whereSeparator: { !$0.isNumber }).compactMap { Int64($0) }
        // The project folder itself is an entry too.
        guard numbers.count >= 2, numbers[0] == Int64(files.count + 1), numbers[1] == files.reduce(0, { $0 + $1.size }) else {
            throw PipelineError.user("the archive is not complete; the project was kept")
        }
    }

    private func publish(_ zip: URL, name: String, root: URL) throws -> URL {
        let folder = ProjectArchives.directory(root)
        var n = 1
        while true {
            let target = folder.appendingPathComponent(n == 1 ? "\(name).zip" : "\(name) \(n).zip")
            // Never replaces an older archive.
            if renamex_np(zip.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            guard errno == EEXIST else { throw PipelineError.user("cannot save the archive: \(String(cString: strerror(errno)))") }
            n += 1
        }
    }

    /// Room for the smaller footage and the zip. Running out later is safe too: the project is only read.
    private func checkSpace(_ total: Int64, stage: URL) throws(PipelineError) {
        guard let free = (try? stage.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage, free > 0, free < total + total / 2 else { return }
        let style = ByteCountFormatStyle(style: .file)
        throw .user("Archiving needs about \((total + total / 2).formatted(style)) free for a moment, and \(free.formatted(style)) is free.")
    }
}
