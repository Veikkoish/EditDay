import EditDayCore
import Foundation

/// Blocking file helpers for `ProjectSession` (run on its `SessionIO` queue).
enum SessionFiles {
    /// Activity lines after byte `offset`. If the file shrank (replaced), re-reads from 0 and sets `reset`.
    /// Only complete (newline-terminated) lines are consumed; undecodable lines are skipped.
    struct ActivityRead: Sendable {
        var entries: [ProjectStore.Activity]
        var offset: UInt64
        var reset: Bool
    }

    static func readActivity(_ url: URL, from offset: UInt64) -> ActivityRead {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return ActivityRead(entries: [], offset: 0, reset: offset > 0)
        }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let reset = size < offset
        let start = reset ? 0 : offset
        guard size > start, (try? handle.seek(toOffset: start)) != nil,
              let data = try? handle.readToEnd(), let lastNewline = data.lastIndex(of: 0x0A)
        else { return ActivityRead(entries: [], offset: start, reset: reset) }
        let complete = data[data.startIndex...lastNewline]
        let entries = complete.split(separator: 0x0A).compactMap {
            try? JSONDecoder().decode(ProjectStore.Activity.self, from: Data($0))
        }
        return ActivityRead(entries: entries, offset: start + UInt64(complete.count), reset: reset)
    }

    static let derivedFiles = [TranscriptFiles.wordsFile, TranscriptFiles.captionsFile, RenderProject.recordFile]

    /// mtime + size of the derived files the content depends on.
    static func derivedSignature(_ projectDir: URL) -> [String] {
        derivedFiles.map { rel in
            let attrs = try? FileManager.default.attributesOfItem(atPath: projectDir.appendingPathComponent(rel).path)
            let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let size = (attrs?[.size] as? Int) ?? -1
            return "\(rel):\(mtime):\(size)"
        }
    }

    /// Everything a refresh needs, read in one go.
    struct Loaded: Sendable {
        var snapshot: ProjectSnapshot
        var content: SessionContent?
        var history: HistoryState?
        var activity: ActivityRead
        var derived: [String]
    }

    /// Loads the snapshot; rebuilds content/history only when `previousDigest`/`previousDerived` differ.
    static func load(projectDir: URL, previousDigest: String?, previousDerived: [String]?,
                     activityOffset: UInt64) throws(PipelineError) -> Loaded {
        let store = ProjectStore(directory: projectDir)
        let derived = derivedSignature(projectDir)
        let snapshot = try wrapStore { () throws(StoreError) in try store.loadSnapshot() }
        let projectChanged = snapshot.digest != previousDigest
        var content: SessionContent?
        if projectChanged || derived != previousDerived {
            content = try SessionContent.load(project: snapshot.project, projectDir: projectDir)
        }
        let history = projectChanged ? try? HistoryService(projectDir: projectDir).state(upTo: snapshot.version) : nil
        let activity = readActivity(store.activityFile, from: activityOffset)
        return Loaded(snapshot: snapshot, content: content, history: history, activity: activity, derived: derived)
    }
}
