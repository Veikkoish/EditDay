import Foundation

/// The conversation of one project, `agent-chat.json`: what the chat shows, and the session Claude Code can go on with.
public struct ChatLog: Codable, Sendable, Equatable {
    public static let fileName = "agent-chat.json"
    static let mostEntries = 400

    public struct Entry: Codable, Sendable, Equatable, Identifiable {
        public enum Role: String, Codable, Sendable { case user, agent, step, note, problem }
        public enum State: String, Codable, Sendable { case running, asking, done, failed, refused }
        public struct Edit: Codable, Sendable, Equatable {
            public var version: Int
            public var summary: String
            public init(version: Int, summary: String) { self.version = version; self.summary = summary }
        }
        public var id: String
        public var role: Role
        public var text: String
        /// Steps only.
        public var state: State?
        /// The command or file of a step.
        public var detail: String?
        /// Why it asks.
        public var question: String?
        /// Versions of the project this step made.
        public var edits: [Edit]?

        public init(id: String = UUID().uuidString, role: Role, text: String, state: State? = nil, detail: String? = nil) {
            self.id = id; self.role = role; self.text = text; self.state = state; self.detail = detail
        }
    }

    public var session: String?
    /// `opus`, `sonnet`, …; nil = what Claude Code uses by itself.
    public var model: String?
    public var entries: [Entry] = []
    /// The answer still being written.
    private var writing = false

    private enum CodingKeys: String, CodingKey { case session, model, entries }

    public init() {}

    // MARK: - What happens

    public mutating func say(_ text: String) {
        writing = false
        entries.append(Entry(role: .user, text: text))
        if entries.count > Self.mostEntries { entries.removeFirst(entries.count - Self.mostEntries) }
    }

    public mutating func note(_ text: String) { writing = false; entries.append(Entry(role: .note, text: text)) }

    public mutating func apply(_ event: AgentEvent) {
        switch event {
        case .started(let session, _): self.session = session
        case .writing(let text):
            if writing, let last = entries.indices.last { entries[last].text += text } else {
                entries.append(Entry(role: .agent, text: text)); writing = true
            }
        case .said(let text):
            if writing, let last = entries.indices.last { entries[last].text = text } else if !text.isEmpty { entries.append(Entry(role: .agent, text: text)) }
            writing = false
        case .using(let id, let tool, let input):
            writing = false
            guard step(id) == nil else { return }
            let (text, detail) = Self.describe(tool: tool, input: input)
            entries.append(Entry(id: id, role: .step, text: text, state: .running, detail: detail))
        case .used(let id, _, let failed):
            guard let i = step(id), entries[i].state != .refused else { return }
            entries[i].state = failed ? .failed : .done
        case .finished(let problem):
            writing = false
            settle()
            if let problem { entries.append(Entry(role: .problem, text: problem)) }
        case .asks, .withdrew, .wants: break
        }
    }

    /// The step a question is about: the same one it announced, or the last with the same input.
    public mutating func ask(tool: String, input: JSONValue, why: String) -> String {
        let (text, detail) = Self.describe(tool: tool, input: input)
        let i = entries.lastIndex { $0.role == .step && $0.state == .running && $0.detail == detail && $0.text == text }
        if let i { entries[i].state = .asking; entries[i].question = why; return entries[i].id }
        var entry = Entry(role: .step, text: text, state: .asking, detail: detail)
        entry.question = why
        writing = false
        entries.append(entry)
        return entry.id
    }

    public mutating func answered(_ id: String, allowed: Bool) {
        guard let i = step(id), entries[i].state == .asking else { return }
        entries[i].state = allowed ? .running : .refused
        entries[i].question = nil
    }

    public mutating func add(_ edits: [Entry.Edit], to id: String) {
        guard !edits.isEmpty, let i = step(id) else { return }
        entries[i].edits = (entries[i].edits ?? []) + edits
    }

    /// Nothing runs any more: after the end, a crash or a restart of the app.
    public mutating func settle() {
        for i in entries.indices where entries[i].state == .running || entries[i].state == .asking {
            entries[i].state = .failed; entries[i].question = nil
        }
    }

    private func step(_ id: String) -> Int? { entries.lastIndex { $0.id == id && $0.role == .step } }

    // MARK: - Words

    static func describe(tool: String, input: JSONValue) -> (text: String, detail: String?) {
        let fields = input.objectValue ?? [:]
        func name(_ key: String) -> String? { fields[key]?.stringValue.map { ($0 as NSString).lastPathComponent } }
        switch tool {
        case "Bash": return (fields["description"]?.stringValue ?? "Runs a command", fields["command"]?.stringValue)
        case "Read": return ("Reads \(name("file_path") ?? "a file")", fields["file_path"]?.stringValue)
        case "Glob", "Grep": return ("Looks for \(fields["pattern"]?.stringValue ?? "files")", fields["path"]?.stringValue)
        case "Write": return ("Writes \(name("file_path") ?? "a file")", fields["file_path"]?.stringValue)
        case "Edit", "MultiEdit": return ("Changes \(name("file_path") ?? "a file")", fields["file_path"]?.stringValue)
        case "WebFetch": return ("Opens a web page", fields["url"]?.stringValue)
        case "WebSearch": return ("Searches the web", fields["query"]?.stringValue)
        case "TodoWrite": return ("Plans its steps", nil)
        default: return ("Uses \(tool)", nil)
        }
    }

    /// The last of the conversation in words, for a session that has to start over.
    public func recap(limit: Int = 6000) -> String? {
        var lines: [String] = [], size = 0
        for entry in entries.reversed() where entry.role == .user || entry.role == .agent {
            let line = (entry.role == .user ? "User: " : "You: ") + entry.text.prefix(1500)
            guard size + line.count <= limit else { break }
            lines.append(line); size += line.count
        }
        return lines.isEmpty ? nil : lines.reversed().joined(separator: "\n")
    }

    // MARK: - File

    /// An unreadable file is an empty conversation.
    public static func load(projectDir: URL) -> ChatLog {
        guard let data = try? Data(contentsOf: projectDir.appendingPathComponent(fileName)),
              var log = try? JSONDecoder().decode(ChatLog.self, from: data) else { return ChatLog() }
        log.settle()
        return log
    }

    public func save(projectDir: URL) throws(StoreError) {
        let url = projectDir.appendingPathComponent(Self.fileName)
        // Never bring back a folder that was moved or deleted.
        guard FileIO.exists(projectDir) else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return }
        try FileIO.writeAtomically(data, to: url)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
