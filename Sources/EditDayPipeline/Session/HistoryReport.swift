import EditDayCore
import Foundation

/// `eday history [--revert N] [--limit 20]` result.
public struct HistoryReport: Codable, Sendable, Equatable {
    /// Newest first.
    public var entries: [HistoryEntry]
    public var total: Int
    public var state: HistoryState
    /// Set after `--revert`: the version restored and the new version written.
    public var revertedTo: Int?
    public var newVersion: Int?

    public var humanLines: [String] {
        var lines: [String] = []
        if let revertedTo, let newVersion { lines.append("reverted to v\(revertedTo) (now v\(newVersion))") }
        let undo = state.undoTarget.map { "v\($0)" } ?? "none"
        let redo = state.redoTarget.map { "v\($0)" } ?? "none"
        lines.append("history: \(total) versions, head v\(state.head); undo → \(undo), redo → \(redo)")
        for e in entries.prefix(27) {
            let time = e.time.map { String($0.prefix(16)).replacingOccurrences(of: "T", with: " ") } ?? "-"
            let summary = e.summary.count > 60 ? String(e.summary.prefix(57)) + "..." : e.summary
            lines.append("  v\(e.version)  \(time)  \(e.command)  \(summary)")
        }
        if total > entries.count { lines.append("  … \(total - entries.count) older") }
        return Array(lines.prefix(30))
    }
}

public struct ShowHistory: Sendable {
    public init() {}

    /// Lists the newest `limit` versions; with `revert`, first writes that version's content as a new version.
    public func run(revert: Int? = nil, limit: Int = 20, projectDir: URL) throws(PipelineError) -> HistoryReport {
        let service = HistoryService(projectDir: projectDir)
        var revertedTo: Int?, newVersion: Int?
        if let revert {
            let saved = try service.revert(to: revert)
            revertedTo = revert
            newVersion = saved.version
        }
        let store = ProjectStore(directory: projectDir)
        let current = try wrapStore { () throws(StoreError) in try store.load() }.version
        let all = try service.entries()
        return HistoryReport(entries: Array(all.reversed().prefix(min(max(limit, 0), 27))), total: all.count,
                             state: HistoryService.state(of: all.filter { $0.version <= current }), revertedTo: revertedTo, newVersion: newVersion)
    }
}
