import EditDayCore
import EditDayPipeline
import Foundation
import Observation

/// The conversations with the agent about one project: the open ones as tabs, the others as history.
@MainActor @Observable
final class AgentTabs {
    private(set) var tabs: [AgentModel] = []
    private(set) var current: AgentModel
    /// Every saved conversation, newest first, open or not.
    private(set) var chats: [ChatStore.Summary]
    @ObservationIgnored weak var project: ProjectModel? { didSet { for tab in tabs { tab.project = project } } }
    @ObservationIgnored private let store: ChatStore
    @ObservationIgnored private let chat: AgentChat
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Tabs that were closed while their last words were still being written to disk.
    @ObservationIgnored private var closed: [AgentModel] = []

    /// Some conversation is being answered.
    var working: Bool { tabs.contains(where: \.working) }
    /// Conversations that are not open, for the history menu.
    var history: [ChatStore.Summary] {
        let open = Set(tabs.map(\.id))
        return chats.filter { !open.contains($0.id) }
    }

    init(directory: URL, paths: EditDayPaths, bundle: Bundle = .main) {
        store = ChatStore(projectDir: directory)
        chat = AgentChat(projectDir: directory, paths: paths, eday: bundle.bundleURL.appendingPathComponent("Contents/MacOS/eday"),
                         skills: (bundle.resourceURL ?? bundle.bundleURL).appendingPathComponent("skills"))
        let index = store.index()
        chats = index.chats
        var open: [AgentModel] = []
        for id in index.open { if let log = store.load(id) { open.append(AgentModel(id: id, log: log, chat: chat, store: store)) } }
        if open.isEmpty { open = [AgentModel(chat: chat, store: store)] }
        tabs = open
        current = open.first { $0.id == index.current } ?? open[open.count - 1]
        for tab in tabs { attach(tab) }
    }

    func select(_ tab: AgentModel) {
        guard tabs.contains(where: { $0 === tab }) else { return }
        current = tab
        save()
    }

    /// A new conversation in a tab of its own, or the empty one that is open already.
    func new() {
        if let empty = tabs.first(where: { $0.log.entries.isEmpty }) { return select(empty) }
        var log = ChatLog()
        log.model = current.log.model
        add(AgentModel(log: log, chat: chat, store: store))
    }

    /// Brings back a conversation from the history.
    func open(_ id: String) {
        if let tab = tabs.first(where: { $0.id == id }) { return select(tab) }
        guard let log = store.load(id) else {
            project?.statusLine = "This conversation cannot be read. Its file is left as it is."
            return
        }
        let unused = current.log.entries.isEmpty && current.draft.isEmpty ? current : nil
        add(AgentModel(id: id, log: log, chat: chat, store: store))
        tabs.removeAll { $0 === unused }
    }

    /// Closes the tab. The conversation stays in the history.
    func close(_ tab: AgentModel) {
        guard !tab.working, let i = tabs.firstIndex(where: { $0 === tab }) else { return }
        tabs.remove(at: i)
        closed.append(tab)
        if tabs.isEmpty { new() } else if current === tab { current = tabs[min(i, tabs.count - 1)] }
        save()
    }

    /// Deletes the conversation for good. The project keeps every edit.
    func delete(_ tab: AgentModel) {
        guard !tab.working else { return }
        close(tab)
        chats.removeAll { $0.id == tab.id }
        save()
        let store = store, before = saving
        saving = Task {
            await before?.value
            await tab.finishSaves()
            do { try store.delete(tab.id) } catch { project?.statusLine = "The conversation could not be deleted: \(error)" }
        }
    }

    /// The project closes.
    func close() {
        for tab in tabs { tab.close() }
        save()
    }

    func finishSaves() async {
        for tab in tabs + closed { await tab.finishSaves() }
        await saving?.value
    }

    /// For snapshots.
    func show(_ logs: [ChatLog], working: Bool) {
        tabs = logs.map { AgentModel(log: $0, chat: chat, store: store) }
        current = tabs[tabs.count - 1]
        current.show(working: working)
        for tab in tabs { attach(tab) }
    }

    private func add(_ tab: AgentModel) {
        tabs.append(tab)
        attach(tab)
        current = tab
        save()
    }

    private func attach(_ tab: AgentModel) {
        tab.project = project
        tab.said = { [weak self] tab in
            guard let self else { return }
            chats.removeAll { $0.id == tab.id }
            chats.insert(.init(id: tab.id, title: tab.log.title, changed: Date()), at: 0)
            save()
        }
    }

    /// One write after the other, the newest state last.
    private func save() {
        let saved = Set(chats.map(\.id))
        let index = ChatStore.Index(chats: chats, open: tabs.map(\.id).filter(saved.contains), current: current.id)
        let store = store, before = saving
        // A project without conversations gets no folder for them.
        guard !chats.isEmpty || before != nil else { return }
        saving = Task.detached(priority: .utility) {
            await before?.value
            try? store.save(index)
        }
    }
}
