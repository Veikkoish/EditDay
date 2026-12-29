import EditDayCore
import EditDayInboxKit
import Foundation

/// What this Mac has done with the inbox, `inbox/state.json`: so nothing is made or added twice.
struct InboxState: Codable, Equatable {
    /// The phone's id of a new project → `project.id`.
    var made: [String: String] = [:]
    /// Added to a project, but perhaps not told to the server yet.
    var added: Set<String> = []
    var problems: [String: String] = [:]
    /// The phone's id of a new project → the folder title chosen for it, written before the project is made. After a crash the empty project
    /// of that title is taken instead of a second one.
    var making: [String: String]?
    /// `project.id` → the videos it got from the phone, for their order.
    var clips: [String: [Clip]]?

    struct Clip: Codable, Equatable {
        var mediaId: String
        var place: Int
    }

    static func load(_ folder: URL) -> InboxState {
        (try? JSONDecoder().decode(InboxState.self, from: Data(contentsOf: folder.appendingPathComponent("state.json")))) ?? InboxState()
    }

    func save(_ folder: URL) throws(PipelineError) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let file = folder.appendingPathComponent("state.json")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try encoder.encode(self).write(to: file, options: .atomic)
        } catch { throw .user("Cannot write \(file.path): \(error.localizedDescription)") }
    }
}

/// The last thing the server said about files that are not here yet, `inbox/note.json`, so that `eday status` can say it without a network.
struct InboxNote: Codable, Equatable {
    struct Count: Codable, Equatable {
        var sending = 0
        var ready = 0
    }
    var at: Date
    /// By `project.id`.
    var files: [String: Count]

    static func save(_ waiting: InboxWaiting, _ state: InboxState, _ folder: URL) {
        var files: [String: Count] = [:]
        for item in waiting.items { if let id = item.project ?? item.wanted.flatMap({ state.made[$0] }) { files[id, default: Count()].ready += 1 } }
        for some in waiting.coming { if let id = some.project ?? some.wanted.flatMap({ state.made[$0] }) { files[id, default: Count()].sending += some.files } }
        let file = folder.appendingPathComponent("note.json")
        if files.isEmpty { try? FileManager.default.removeItem(at: file); return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? JSONEncoder().encode(InboxNote(at: Date(), files: files)).write(to: file, options: .atomic)
    }

    /// Nil when everything the phone sent to this project is here, as far as this Mac knows.
    static func warning(project: String, paths: EditDayPaths, now: Date = Date()) -> String? {
        let file = paths.home.appendingPathComponent("inbox/note.json")
        guard let note = try? JSONDecoder().decode(InboxNote.self, from: Data(contentsOf: file)), let count = note.files[project] else { return nil }
        var parts: [String] = []
        if count.sending > 0 { parts.append("\(count.sending) still being sent from the phone") }
        if count.ready > 0 { parts.append("\(count.ready) not fetched yet") }
        let minutes = Int(now.timeIntervalSince(note.at) / 60)
        return "more media for this project: \(parts.joined(separator: ", ")) (\(minutes) min ago); get it with eday inbox fetch before a rough cut"
    }
}
