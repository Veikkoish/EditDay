import EditDayCore
import EditDayPipeline
import Foundation
import Observation

/// The chat with Claude Code about one project.
@MainActor @Observable
final class AgentModel {
    /// Names Claude Code knows; they always mean its newest model of that kind.
    static let models: [(id: String?, title: String)] = [(nil, "Default Model"), ("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku")]

    private(set) var log: ChatLog
    var draft = ""
    private(set) var working = false
    @ObservationIgnored private var turn: AgentTurn?
    private(set) var stopping = false
    /// The question each waiting step asks.
    @ObservationIgnored private var questions: [String: String] = [:]
    @ObservationIgnored weak var project: ProjectModel?
    @ObservationIgnored private let chat: AgentChat
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?

    var canSend: Bool { !working && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    init(directory: URL, paths: EditDayPaths, bundle: Bundle = .main) {
        log = ChatLog.load(projectDir: directory)
        chat = AgentChat(projectDir: directory, paths: paths, eday: bundle.bundleURL.appendingPathComponent("Contents/MacOS/eday"),
                         skills: (bundle.resourceURL ?? bundle.bundleURL).appendingPathComponent("skills"))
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
        log.say(text)
        save()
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
        case .startedOver: log.note("Claude started a new session and was told the last of this conversation.")
        case .ended(let problem):
            log.apply(.finished(problem: problem))
            if stopping { log.note("Stopped.") }
            turn = nil; working = false; stopping = false; questions = [:]
        }
        if case .event(.writing) = update { return }
        save()
    }

    func choose(model: String?) { log.model = model; save() }

    /// Empties the chat. The project keeps every edit.
    func startOver() {
        guard !working else { return }
        let model = log.model
        log = ChatLog()
        log.model = model
        save()
    }

    // MARK: - Undo

    /// Whether `edit` is the last thing that happened to the project.
    func isNewest(_ edit: ChatLog.Entry.Edit) -> Bool { edit.version == project?.version }

    func undo(_ edit: ChatLog.Entry.Edit) {
        project?.revert(before: ProjectStore.Activity(time: "", command: "", summary: edit.summary, version: edit.version))
    }

    /// One write after the other, the newest state last.
    private func save() {
        let log = log, directory = chat.projectDir, before = saving
        saving = Task.detached(priority: .utility) {
            await before?.value
            try? log.save(projectDir: directory)
        }
    }

    func finishSaves() async { await saving?.value }

    /// For snapshots.
    func show(_ log: ChatLog, working: Bool) { self.log = log; self.working = working }
}
