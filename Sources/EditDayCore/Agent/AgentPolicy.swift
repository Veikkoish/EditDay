import Foundation

/// What Claude Code may do in the chat without asking. Exactly one plain `eday` command on this project, from a list; reading
/// inside the project. Everything else is a question to the user, and a few things are never done.
public struct AgentPolicy: Sendable {
    public enum Decision: Sendable, Equatable {
        case allow
        /// Why the user is asked, for the question in the chat.
        case ask(String)
        /// What Claude is told.
        case deny(String)
    }

    public let project: URL
    /// The `eday` beside the app, as an absolute path is fine too.
    public let eday: String?
    /// Folders besides the project that may be read: the skills.
    public let readable: [URL]
    /// What `eday transcribe` uses when no engine is named.
    public let speechEngine: String

    public init(project: URL, eday: String? = nil, readable: [URL] = [], speechEngine: String = "whisper") {
        self.project = project; self.eday = eday; self.readable = readable; self.speechEngine = speechEngine
    }

    public func decide(tool: String, input: JSONValue) -> Decision {
        let input = input.objectValue ?? [:]
        switch tool {
        case "Bash":
            if input["run_in_background"] == .bool(true) { return .deny("Run it in the foreground, so it can be shown and stopped.") }
            guard let command = input["command"]?.stringValue else { return .ask("It wants to run a command.") }
            return decide(command: command)
        case "Read", "Glob", "Grep":
            let path = input["file_path"]?.stringValue ?? input["path"]?.stringValue ?? project.path
            let url = resolve(path)
            if Self.isSecret(url) { return .deny("Keys and secrets are never read.") }
            return ([project] + readable).contains { Self.contains($0, url) } ? .allow : .ask("It wants to read outside this project.")
        case "Write", "Edit", "MultiEdit", "NotebookEdit":
            let url = resolve(input["file_path"]?.stringValue ?? input["notebook_path"]?.stringValue ?? "")
            if Self.isSecret(url) { return .deny("Keys and secrets are never written.") }
            if isManaged(url) { return .deny("EditDay looks after this file. Change the project with eday.") }
            return .ask("It wants to change a file.")
        case "TodoWrite": return .allow
        case "WebFetch", "WebSearch": return .ask("It wants to use the web.")
        default: return .ask("It wants to use \(tool).")
        }
    }

    // MARK: - Commands

    func decide(command: String) -> Decision {
        guard let words = ShellWords.plain(command) else { return .ask("It is more than one plain EditDay command.") }
        guard let program = words.first, program == "eday" || program == eday else { return .ask("It is not an EditDay command.") }
        let arguments = Array(words.dropFirst())
        guard let name = arguments.first else { return .allow }
        // After `--` these are plain words, not a request for help.
        let options = arguments.prefix { $0 != "--" }
        if options.contains("--help") || options.contains("-h") || name == "help" { return .allow }
        guard let rule = Self.commands[name] else { return .ask(Self.reasons[name] ?? "This command always asks.") }
        if case .only(let parts) = rule {
            // Options may stand before the part's name; then it is not clear enough.
            guard arguments.count > 1, parts.contains(arguments[1]) else {
                return .ask(Self.reasons[arguments.prefix(2).joined(separator: " ")] ?? "This command always asks.")
            }
        }
        // The rest is a sentence, not a file, whatever it looks like.
        if name == "todo" { return .allow }
        if name == "languages", !Self.values(of: "--download", in: arguments).isEmpty { return .ask("It wants to download a language from Apple.") }
        if let reason = paid(name, arguments) { return .ask(reason) }
        if name == "blender", !Self.values(of: "--script", in: arguments).isEmpty { return .ask("It wants to run its own script in Blender.") }
        if name == "grade", arguments.contains("save-look"), arguments.contains("--replace") {
            return .ask("It wants to replace a saved look, which every project can use. This cannot be undone.")
        }
        if name == "style", arguments.contains("--replace") { return .ask("It wants to replace a saved style. This cannot be undone.") }
        for out in Self.values(of: "--out", in: arguments) {
            // Exports replace what is there, so they stay where exports go.
            let url = resolve(out), renders = project.appendingPathComponent("renders")
            if !Self.contains(renders, url) || !(name == "cover" ? ["jpg", "jpeg", "png"] : ["mp4", "srt", "vtt"]).contains(url.pathExtension.lowercased()) {
                return outside(arguments) ?? .ask("It wants to write a file outside the renders folder.")
            }
        }
        return outside(arguments) ?? .allow
    }

    private enum Rule { case any, only(Set<String>) }

    private static let commands: [String: Rule] = [
        "status": .any, "here": .any, "timeline": .any, "transcript": .any, "check": .any, "doctor": .any, "usage": .any, "history": .any,
        "eval": .any, "suggest": .any, "set": .any, "text": .any, "words": .any, "undo": .any, "frame": .any, "sheet": .any,
        "look": .any, "mask": .any, "marks": .any, "camera": .any, "keyframes": .any, "stabilize": .any, "transition": .any, "format": .any, "reframe": .any, "fit": .any, "split": .any, "punch": .any, "freeze": .any, "ramp": .any,
        "grade": .any,
        "captions": .any, "roughcut": .any, "cutlist": .any, "transcribe": .any, "languages": .any, "script": .any, "layout": .any, "background": .any,
        "render": .any, "cover": .any, "subtitles": .any, "cutaway": .any, "cutaways": .any, "ingest": .any, "audio": .any, "sfx": .any,
        "motion": .only(["templates", "add", "render"]),
        "blender": .only(["find", "inspect", "still", "add", "render", "frame", "run"]),
        "assets": .only(["search", "fetch"]),
        "broll": .any,
        "todo": .only(["add", "list"]),
        "style": .only(["list", "show", "save", "apply"]),
    ]

    private static let reasons = [
        "inbox": "It wants to use your server.", "publish": "Publishing always asks.", "open": "It wants to open another project.", "new": "It wants to make a new project.",
        "motion gc": "Deleting files always asks.", "blender gc": "Deleting files always asks.",
        "style delete": "It wants to delete a saved style. This cannot be undone.", "style default": "It wants to change which style is yours.",
        "blender make": "It wants to run its own script in Blender.", "blender edit": "It wants to run its own script in Blender.",
    ]

    private func paid(_ name: String, _ arguments: [String]) -> String? {
        let free = ["apple", "whisper"]
        if name == "transcribe" {
            let engines = Self.values(of: "--engine", in: arguments)
            if !(engines.isEmpty ? [speechEngine] : engines).allSatisfy(free.contains) { return "This speech engine costs money." }
        }
        if name == "assets", !Self.values(of: "--source", in: arguments).allSatisfy(["openverse", "wikipedia", "giphy"].contains) {
            return "This picture search costs money."
        }
        return nil
    }

    /// `--option value` and `--option=value`; an option without a value gives an empty one.
    private static func values(of option: String, in arguments: [String]) -> [String] {
        arguments.indices.compactMap { i in
            if arguments[i] == option { return i + 1 < arguments.count ? arguments[i + 1] : "" }
            return arguments[i].hasPrefix(option + "=") ? String(arguments[i].dropFirst(option.count + 1)) : nil
        }
    }

    /// Another project, or a path that leaves this one.
    private func outside(_ arguments: [String]) -> Decision? {
        for path in Self.values(of: "--project", in: arguments) where resolve(path).path != Self.clean(project).path {
            return .ask("It wants to change another project.")
        }
        for argument in arguments {
            // `--out=/x`, `image=/x` and `@/x` name files too.
            for part in [argument] + argument.split(separator: "=", maxSplits: 1).dropFirst().map(String.init) {
                let path = part.hasPrefix("@") ? String(part.dropFirst()) : part
                guard path.hasPrefix("/") || path.hasPrefix("~") || path.split(separator: "/").contains("..") else { continue }
                let url = resolve(path)
                if Self.isSecret(url) { return .deny("Keys and secrets are never read.") }
                if !([project] + readable).contains(where: { Self.contains($0, url) }) { return .ask("It uses a file outside this project.") }
            }
        }
        return nil
    }

    // MARK: - Paths

    private func resolve(_ path: String) -> URL {
        if path.hasPrefix("~") { return Self.clean(URL(fileURLWithPath: (path as NSString).expandingTildeInPath)) }
        return Self.clean(path.hasPrefix("/") ? URL(fileURLWithPath: path) : project.appendingPathComponent(path))
    }

    private static func clean(_ url: URL) -> URL { url.standardizedFileURL.resolvingSymlinksInPath() }

    static func contains(_ folder: URL, _ url: URL) -> Bool {
        let folder = clean(folder).pathComponents, path = clean(url).pathComponents
        return path.count >= folder.count && Array(path.prefix(folder.count)) == folder
    }

    static func isSecret(_ url: URL) -> Bool {
        url.pathComponents.contains { let name = $0.lowercased(); return name == "secrets" || name == ".env" || name.hasPrefix(".env.") || name == ".ssh" }
    }

    private func isManaged(_ url: URL) -> Bool {
        guard Self.contains(project, url) else { return false }
        let parts = url.pathComponents.dropFirst(Self.clean(project).pathComponents.count)
        guard let first = parts.first?.lowercased() else { return true }
        return [".history", "derived", ChatStore.folderName].contains(first) || (parts.count == 1 && first.hasSuffix(".json")) || first == ".lock"
    }
}

/// The words of a command that a shell would only split and unquote.
enum ShellWords {
    /// Nil when it holds anything a shell acts on: several commands, substitutions, redirects, wildcards, comments.
    static func plain(_ command: String) -> [String]? {
        enum Quote { case single, double }
        var words: [String] = [], word = "", inWord = false, quote: Quote?
        var characters = Array(command.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars)[...]
        while let c = characters.popFirst() {
            switch quote {
            case .single:
                if c == "'" { quote = nil } else { word.unicodeScalars.append(c) }
            case .double:
                if c == "\"" { quote = nil; continue }
                if c == "$" || c == "`" || c == "!" { return nil }
                if c == "\\" {
                    guard let next = characters.popFirst(), next == "\"" || next == "\\" else { return nil }
                    word.unicodeScalars.append(next)
                } else { word.unicodeScalars.append(c) }
            case nil:
                switch c {
                case "'": quote = .single; inWord = true
                case "\"": quote = .double; inWord = true
                case " ", "\t":
                    if inWord { words.append(word); word = ""; inWord = false }
                default:
                    // zsh also replaces a word that starts with "=".
                    guard !c.properties.isWhitespace, !";&|<>()$`\\*?[]{}~!#^\n\r".unicodeScalars.contains(c), inWord || c != "=" else { return nil }
                    word.unicodeScalars.append(c); inWord = true
                }
            }
        }
        guard quote == nil else { return nil }
        if inWord { words.append(word) }
        return words.isEmpty ? nil : words
    }
}
