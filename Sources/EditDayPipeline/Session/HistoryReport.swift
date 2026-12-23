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
    /// Why `project.json` cannot be read; the versions can still be restored.
    public var damage: String?

    public var humanLines: [String] {
        var lines: [String] = []
        if let revertedTo, let newVersion { lines.append("reverted to v\(revertedTo) (now v\(newVersion))") }
        if let damage {
            lines.append("project.json cannot be read: \(damage). Bring a version back with eday history --revert <N>")
        }
        let undo = state.undoTarget.map { "v\($0)" } ?? "none"
        let redo = state.redoTarget.map { "v\($0)" } ?? "none"
        lines.append("history: \(total) versions, head v\(state.head); undo → \(undo), redo → \(redo)")
        for e in entries.prefix(27) {
            let time = e.time.map { Self.clock($0) } ?? "-"
            let summary = e.summary.count > 60 ? String(e.summary.prefix(57)) + "..." : e.summary
            lines.append("  v\(e.version)  \(time)  \(e.command)  \(summary)")
        }
        if total > entries.count { lines.append("  … \(total - entries.count) older") }
        return Array(lines.prefix(30))
    }

    /// Saved times are UTC; people read their own clock.
    static func clock(_ saved: String, in zone: TimeZone = .current) -> String {
        guard let date = try? Date(saved, strategy: .iso8601) else { return saved }
        return date.formatted(Date.ISO8601FormatStyle(dateTimeSeparator: .space, timeZone: zone).year().month().day().time(includingFractionalSeconds: false))
            .prefix(16).description
    }
}

public struct ShowHistory: Sendable {
    public init() {}

    /// Lists the newest `limit` versions; with `revert`, first writes that version's content as a new version.
    public func run(revert: Int? = nil, limit: Int = 20, projectDir: URL) throws(PipelineError) -> HistoryReport {
        let service = HistoryService(projectDir: projectDir)
        let store = ProjectStore(directory: projectDir)
        var revertedTo: Int?, newVersion: Int?
        if let revert {
            newVersion = store.damage() == nil ? try service.revert(to: revert).version : try service.restoreDamaged(to: revert).version
            revertedTo = revert
        }
        let damage = store.damage()
        let current = damage == nil ? try wrapStore { () throws(StoreError) in try store.load() }.version : Int.max
        let all = try service.entries()
        return HistoryReport(entries: Array(all.reversed().prefix(min(max(limit, 0), 27))), total: all.count,
                             state: HistoryService.state(of: all.filter { $0.version <= current }), revertedTo: revertedTo, newVersion: newVersion, damage: damage)
    }
}
