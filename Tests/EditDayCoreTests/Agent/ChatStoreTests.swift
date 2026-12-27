import Foundation
import Testing
@testable import EditDayCore

@Suite struct ChatStoreTests {
    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("chats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func log(_ text: String) -> ChatLog {
        var log = ChatLog()
        log.say(text, at: Date(timeIntervalSince1970: 1_800_000_000))
        return log
    }

    /// As it was written before there were tabs. It stays in its file, and is one of the conversations.
    @Test func theConversationFromBeforeTabsIsKept() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let old = dir.appendingPathComponent("agent-chat.json")
        try Data(#"{"entries":[{"id":"1","role":"user","text":"cut the pauses"},{"id":"2","role":"step","state":"running","text":"x"}],"model":"opus","session":"s"}"#.utf8).write(to: old)
        let store = ChatStore(projectDir: dir), index = store.index()
        #expect(index.chats.map(\.title) == ["cut the pauses"] && index.open == ["first"] && index.current == "first")
        var log = try #require(store.load("first"))
        #expect(log.session == "s" && log.model == "opus" && log.entries.last?.state == .failed, "nothing runs any more")
        log.say("and the retakes")
        try store.save(log, id: "first")
        #expect(store.load("first")?.entries.count == 3 && FileManager.default.fileExists(atPath: old.path))
    }

    @Test func conversationsAndOpenTabsComeBack() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = ChatStore(projectDir: dir)
        #expect(store.index() == ChatStore.Index() && store.bytes() == 0)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(ChatStore.folderName).path), "looking makes nothing")
        for id in ["a", "b", "c"] { try store.save(log(id), id: id) }
        #expect(store.load("a") == log("a").with(id: store.load("a")?.entries.first?.id))
        let early = Date(timeIntervalSince1970: 1), late = Date(timeIntervalSince1970: 2)
        try store.save(ChatStore.Index(chats: [.init(id: "a", title: "A", changed: early), .init(id: "gone", title: "G", changed: late)],
                                       open: ["a", "gone", "b"], current: "gone"))
        let index = store.index()
        #expect(Set(index.chats.map(\.id)) == ["a", "b", "c"] && index.chats.last?.title == "A" && index.open == ["a", "b"] && index.current == "b")
        #expect(store.bytes() > 100)
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("agent-chats/a.json").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        try store.delete("a"); try store.delete("a")
        #expect(store.load("a") == nil && store.index().chats.count == 2)
    }

    @Test func aFileThatCannotBeReadIsLeftAlone() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = ChatStore(projectDir: dir), old = dir.appendingPathComponent("agent-chat.json")
        try Data("junk".utf8).write(to: old)
        #expect(store.index() == ChatStore.Index())
        try store.save(log("new"), id: "n")
        #expect(store.index().chats.map(\.id) == ["n"])
        #expect(try Data(contentsOf: old) == Data("junk".utf8))
        // A project folder that is gone stays gone.
        try FileManager.default.removeItem(at: dir)
        try store.save(log("x"), id: "x")
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }
}

private extension ChatLog {
    func with(id: String?) -> ChatLog {
        var log = self
        if let id { log.entries[0].id = id }
        return log
    }
}
