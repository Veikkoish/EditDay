import EditDayCore
import EditDayPipeline
import Foundation
import Observation

/// One conversation with the agent (Claude Code) about one project.
@MainActor @Observable
final class AgentModel: Identifiable {
    let id: String
    /// Names Claude Code knows; they always mean its newest model of that kind.
    static let models: [(id: String?, title: String)] = [(nil, "Default Model"), ("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku")]

    private(set) var log: ChatLog
    var draft = ""
    private(set) var working = false
    @ObservationIgnored private var turn: AgentTurn?
    private(set) var stopping = false
    /// The user said something.
    @ObservationIgnored var said: ((AgentModel) -> Void)?
    /// The question each waiting step asks.
    @ObservationIgnored private var questions: [String: String] = [:]
    @ObservationIgnored weak var project: ProjectModel?
    @ObservationIgnored private let chat: AgentChat
    @ObservationIgnored private let store: ChatStore
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?

    var canSend: Bool { !working && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// It asks something and waits.
    var asking: Bool { working && log.entries.last { $0.role == .step }?.state == .asking }

    init(id: String = UUID().uuidString, log: ChatLog = ChatLog(), chat: AgentChat, store: ChatStore) {
        self.id = id; self.log = log; self.chat = chat; self.store = store
    }

    func close() {
        turn?.stop()
        listening?.cancel()
        log.settle()
        save()
    }

    // MARK: - Talking

    func send() {
        guard canSend, let project else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let here = HereReport.make(state: project.uiState, content: project.content, version: project.version, projectDir: project.directory)
        let request = AgentRequest(text: text, context: Array(here.humanLines.prefix(30)), model: log.model, session: log.session, recap: log.recap())
        draft = ""
        log.say(text, at: Date())
        save()
        said?(self)
        let turn = chat.send(request)
        self.turn = turn; working = true
        listening = Task { [weak self] in
            for await update in turn.updates {
                guard let self, !Task.isCancelled else { return }
                self.hear(update)
            }
        }
    }

    func stop() {
        guard let turn, !stopping else { return }
        stopping = true
        turn.stop()
    }

    func answer(_ step: String, allow: Bool) {
        guard let request = questions.removeValue(forKey: step) else { return }
        log.answered(step, allowed: allow)
        turn?.answer(request, allow: allow)
    }

    private func hear(_ update: AgentUpdate) {
        switch update {
        case .event(let event): log.apply(event)
        case .question(let request, let tool, let input, let why): questions[log.ask(tool: tool, input: input, why: why)] = request
        case .questionGone(let request):
            for (step, asked) in questions where asked == request { questions[step] = nil; log.answered(step, allowed: false) }
        case .edits(let step, let edits): log.add(edits, to: step)
        case .startedOver: log.note("The agent started a new session and was told the last of this conversation.")
        case .ended(let problem):
            log.apply(.finished(problem: problem))
            if stopping { log.note("Stopped.") }
            turn = nil; working = false; stopping = false; questions = [:]
        }
        if case .event(.writing) = update { return }
        save()
    }

    func choose(model: String?) { log.model = model; save() }

    // MARK: - Undo

    /// Whether `edit` is the last thing that happened to the project.
    func isNewest(_ edit: ChatLog.Entry.Edit) -> Bool { edit.version == project?.version }

    func undo(_ edit: ChatLog.Entry.Edit) {
        project?.revert(before: ProjectStore.Activity(time: "", command: "", summary: edit.summary, version: edit.version))
    }

    /// One write after the other, the newest state last.
    private func save() {
        guard !log.entries.isEmpty else { return }
        let log = log, id = id, store = store, before = saving
        saving = Task.detached(priority: .utility) {
            await before?.value
            try? store.save(log, id: id)
        }
    }

    func finishSaves() async { await saving?.value }

    /// For snapshots.
    func show(working: Bool) { self.working = working }
}
