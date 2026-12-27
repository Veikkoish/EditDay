import Foundation

/// The conversations of one project: a file each in `agent-chats/`, and `agent-chat.json`, the only one there was before there
/// were tabs, which stays where it is. Nothing is forgotten until the user deletes it.
public struct ChatStore: Sendable {
    /// A conversation without its words.
    public struct Summary: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String
        public var changed: Date
        public init(id: String, title: String, changed: Date) { self.id = id; self.title = title; self.changed = changed }
    }

    /// Which conversations are open as tabs. Everything in it but that can be found out again from the files.
    public struct Index: Codable, Sendable, Equatable {
        public var chats: [Summary] = []
        public var open: [String] = []
        public var current: String?
        public init(chats: [Summary] = [], open: [String] = [], current: String? = nil) {
            self.chats = chats; self.open = open; self.current = current
        }
    }

    public static let folderName = "agent-chats"
    /// The id of the conversation in `agent-chat.json`.
    static let firstID = "first"
    private static let indexName = "index.json"

    public let projectDir: URL
    public init(projectDir: URL) { self.projectDir = projectDir }

    private var folder: URL { projectDir.appendingPathComponent(Self.folderName, isDirectory: true) }

    private func file(_ id: String) -> URL {
        id == Self.firstID ? projectDir.appendingPathComponent(ChatLog.fileName) : folder.appendingPathComponent(id + ".json")
    }

    /// Nil when there is none or it cannot be read; such a file is left alone.
    public func load(_ id: String) -> ChatLog? {
        guard let data = try? Data(contentsOf: file(id)), var log = try? Self.decoder.decode(ChatLog.self, from: data) else { return nil }
        log.settle()
        return log
    }

    public func save(_ log: ChatLog, id: String) throws(StoreError) { try write(log, to: file(id)) }

    public func save(_ index: Index) throws(StoreError) { try write(index, to: folder.appendingPathComponent(Self.indexName)) }

    public func delete(_ id: String) throws(StoreError) {
        do { try FileManager.default.removeItem(at: file(id)) } catch CocoaError.fileNoSuchFile {} catch {
            throw .io(path: file(id).path, message: error.localizedDescription)
        }
    }

    /// The index as the files are: conversations it does not know are added, missing ones dropped. Newest first.
    public func index() -> Index {
        var index = (try? Data(contentsOf: folder.appendingPathComponent(Self.indexName)))
            .flatMap { try? Self.decoder.decode(Index.self, from: $0) } ?? Index()
        let known = Dictionary(index.chats.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        index.chats = files().compactMap { id, changed in
            known[id] ?? load(id).map { Summary(id: id, title: $0.title, changed: changed) }
        }.sorted { ($0.changed, $0.id) > ($1.changed, $1.id) }
        let there = Set(index.chats.map(\.id))
        index.open = index.open.filter(there.contains)
        if index.open.isEmpty, let newest = index.chats.first { index.open = [newest.id] }
        if index.current.map(index.open.contains) != true { index.current = index.open.last }
        return index
    }

    /// What the conversations take on disk.
    public func bytes() -> Int64 {
        let all = files().map { file($0.id) } + [folder.appendingPathComponent(Self.indexName)]
        return all.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    private func files() -> [(id: String, changed: Date)] {
        let own = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                                options: .skipsHiddenFiles)) ?? []
        let ids = own.filter { $0.pathExtension == "json" && $0.lastPathComponent != Self.indexName }.map { $0.deletingPathExtension().lastPathComponent }
        return ((FileIO.exists(file(Self.firstID)) ? [Self.firstID] : []) + ids.filter { $0 != Self.firstID }).map { id in
            (id, (try? file(id).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
        }
    }

    private func write(_ value: some Encodable, to url: URL) throws(StoreError) {
        // Never bring back a folder that was moved or deleted.
        guard FileIO.exists(projectDir), let data = try? Self.encoder.encode(value) else { return }
        try FileIO.writeAtomically(data, to: url)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
