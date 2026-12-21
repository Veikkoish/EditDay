import Foundation

/// Imports media into `<project>/media/` by absolute symlink (default) or copy.
public struct LocalMediaStore: MediaStore {
    public init() {}

    public func importMedia(_ file: URL, intoProject projectDir: URL, copy: Bool,
                            progress: ((Double) -> Void)?) throws(MediaStoreError) -> String {
        let fm = FileManager.default
        let source = file.standardizedFileURL
        guard fm.fileExists(atPath: source.path) else { throw .sourceMissing(path: source.path) }
        let mediaDir = projectDir.appendingPathComponent("media", isDirectory: true)
        do {
            try fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)
            let ext = source.pathExtension
            let stem = source.deletingPathExtension().lastPathComponent
            var index = 1
            while true {
                let name = index == 1 ? source.lastPathComponent : "\(stem)-\(index)" + (ext.isEmpty ? "" : ".\(ext)")
                let dest = mediaDir.appendingPathComponent(name)
                if exists(dest) {
                    if try isSame(dest, as: source, copy: copy) { return "media/\(name)" }
                    index += 1
                    continue
                }
                if copy {
                    try FileCopy.copy(source, to: dest, progress: progress)
                } else {
                    try fm.createSymbolicLink(atPath: dest.path, withDestinationPath: source.path)
                }
                return "media/\(name)"
            }
        } catch let error as MediaStoreError {
            throw error
        } catch {
            throw .io(path: mediaDir.path, message: error.localizedDescription)
        }
    }

    /// True for dangling symlinks too.
    private func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    private func isSame(_ dest: URL, as source: URL, copy: Bool) throws -> Bool {
        let fm = FileManager.default
        if let target = try? fm.destinationOfSymbolicLink(atPath: dest.path) {
            return URL(fileURLWithPath: target).standardizedFileURL.resolvingSymlinksInPath()
                == source.resolvingSymlinksInPath()
        }
        // Regular file: same only if contents are identical (copy mode reuse).
        guard copy else { return false }
        return fm.contentsEqual(atPath: dest.path, andPath: source.path)
    }
}
