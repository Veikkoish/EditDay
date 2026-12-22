import EditDayCore
import Foundation

/// The transcript files as they were before an edit, so a project save that fails (a full disk) does not leave new
/// words under a project whose overlays and captions still count in the old ones. Used under the project lock.
final class TranscriptBackup {
    private var kept: [(file: URL, copy: URL?)] = []

    /// Keeps the current files as hard links: that takes no space, and every writer here replaces a file, never edits it.
    func take(projectDir: URL, engine: String) throws(PipelineError) {
        let fm = FileManager.default
        for name in [TranscriptFiles.wordsFile, ManualTextSync.markerFile, TranscriptFiles.captionsFile, TranscriptFiles.rawFile(engine)] {
            let file = projectDir.appendingPathComponent(name)
            guard fm.fileExists(atPath: file.path) else { kept.append((file, nil)); continue }
            let copy = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).before")
            do {
                try? fm.removeItem(at: copy)  // left by a crash
                try fm.linkItem(at: file, to: copy)
            } catch {
                discard()
                throw .user("cannot keep a copy of \(file.lastPathComponent): \(error.localizedDescription)")
            }
            kept.append((file, copy))
        }
    }

    /// Puts every file back, also ones that did not exist. Renames only, so it works on a full disk.
    func restore() {
        for (file, copy) in kept {
            if let copy { rename(copy.path, file.path) } else { try? FileManager.default.removeItem(at: file) }
        }
        discard()
    }

    func discard() {
        for case let (_, copy?) in kept { try? FileManager.default.removeItem(at: copy) }
        kept = []
    }
}
