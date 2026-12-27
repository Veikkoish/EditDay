import Foundation

/// What Claude Code says while it works, one JSON line each (`--output-format stream-json`). Unknown lines say nothing.
public enum AgentEvent: Sendable, Equatable {
    case started(session: String, model: String?)
    /// More of the answer being written.
    case writing(String)
    /// A finished piece of the answer; replaces what was written of it.
    case said(String)
    case using(id: String, tool: String, input: JSONValue)
    case used(id: String, output: String, failed: Bool)
    /// May it do this? Nothing goes on until it is answered.
    case asks(request: String, tool: String, input: JSONValue, reason: String?)
    /// The question no longer matters.
    case withdrew(request: String)
    /// Something else it wants from us that we do not know.
    case wants(request: String, what: String)
    /// What the session used so far, just before the end of the turn.
    case spent(AgentUsage)
    /// The end of the turn, with what went wrong.
    case finished(problem: String?)

    public static func parse(_ line: Data) -> [AgentEvent] {
        guard let message = (try? JSONDecoder().decode(JSONValue.self, from: line))?.objectValue, let type = message["type"]?.stringValue else { return [] }
        // What helpers of Claude say among themselves.
        let inner = message["parent_tool_use_id"]?.stringValue != nil
        switch type {
        case "system":
            guard message["subtype"]?.stringValue == "init", let session = message["session_id"]?.stringValue else { return [] }
            return [.started(session: session, model: message["model"]?.stringValue)]
        case "stream_event":
            guard !inner, let event = message["event"]?.objectValue, event["type"]?.stringValue == "content_block_delta",
                  let delta = event["delta"]?.objectValue, delta["type"]?.stringValue == "text_delta", let text = delta["text"]?.stringValue else { return [] }
            return [.writing(text)]
        case "assistant":
            return blocks(message).compactMap { block in
                switch block["type"]?.stringValue {
                case "text": inner ? nil : block["text"]?.stringValue.map { .said($0) }
                case "tool_use":
                    if let id = block["id"]?.stringValue, let tool = block["name"]?.stringValue { .using(id: id, tool: tool, input: block["input"] ?? .null) } else { nil }
                default: nil
                }
            }
        case "user":
            return blocks(message).compactMap { block in
                guard block["type"]?.stringValue == "tool_result", let id = block["tool_use_id"]?.stringValue else { return nil }
                return .used(id: id, output: text(block["content"]), failed: block["is_error"] == .bool(true))
            }
        case "control_request":
            guard let id = message["request_id"]?.stringValue, let request = message["request"]?.objectValue else { return [] }
            let what = request["subtype"]?.stringValue ?? ""
            guard what == "can_use_tool", let tool = request["tool_name"]?.stringValue else { return [.wants(request: id, what: what)] }
            return [.asks(request: id, tool: tool, input: request["input"] ?? .object([:]), reason: request["decision_reason"]?.stringValue)]
        case "control_cancel_request":
            return message["request_id"]?.stringValue.map { [.withdrew(request: $0)] } ?? []
        case "result":
            let bad = message["is_error"] == .bool(true) || message["subtype"]?.stringValue != "success"
            let usage = AgentUsage(result: message)
            // Failed before anything was asked: that is not the total of the session.
            let spent = usage.map { bad && $0.dollars == 0 && $0.tokens == 0 ? [] : [AgentEvent.spent($0)] } ?? []
            guard bad else { return spent + [.finished(problem: nil)] }
            let errors = message["errors"]?.arrayValue?.compactMap(\.stringValue).joined(separator: "\n")
            let result = message["result"]?.stringValue
            return spent + [.finished(problem: [result, errors, message["subtype"]?.stringValue].compactMap(\.self).first { !$0.isEmpty } ?? "It stopped.")]
        default: return []
        }
    }

    private static func blocks(_ message: [String: JSONValue]) -> [[String: JSONValue]] {
        message["message"]?.objectValue?["content"]?.arrayValue?.compactMap(\.objectValue) ?? []
    }

    private static func text(_ content: JSONValue?) -> String {
        content?.stringValue ?? content?.arrayValue?.compactMap { $0.objectValue?["text"]?.stringValue }.joined(separator: "\n") ?? ""
    }
}

/// What is said to Claude Code, one JSON line each.
public enum AgentMessage: Sendable, Equatable {
    case hello(request: String)
    case say(String)
    /// Allowed as it was asked, or refused with a word to Claude.
    case answer(request: String, input: JSONValue, refusal: String?)
    case cannot(request: String, what: String)
    case interrupt(request: String)

    public var line: Data {
        var data = (try? JSONEncoder().encode(value)) ?? Data()
        data.append(0x0A)
        return data
    }

    private var value: JSONValue {
        switch self {
        case .hello(let id): ["type": "control_request", "request_id": .string(id), "request": ["subtype": "initialize"]]
        case .say(let text):
            ["type": "user", "session_id": "", "parent_tool_use_id": .null,
             "message": ["role": "user", "content": [["type": "text", "text": .string(text)]]]]
        case .answer(let id, let input, let refusal):
            Self.response(id, ["subtype": "success", "response": refusal.map { ["behavior": "deny", "message": .string($0)] }
                ?? ["behavior": "allow", "updatedInput": input]])
        case .cannot(let id, let what): Self.response(id, ["subtype": "error", "error": .string("EditDay does not support \(what)")])
        case .interrupt(let id): ["type": "control_request", "request_id": .string(id), "request": ["subtype": "interrupt"]]
        }
    }

    private static func response(_ id: String, _ fields: [String: JSONValue]) -> JSONValue {
        ["type": "control_response", "response": .object(fields.merging(["request_id": .string(id)]) { a, _ in a })]
    }
}

/// Cuts output into lines, however it arrives.
public struct LineSplitter: Sendable {
    private var rest = Data()
    /// A line longer than this is not a message; it is dropped.
    static let longest = 64 << 20
    public init() {}

    public mutating func add(_ data: Data) -> [Data] {
        rest.append(data)
        var lines: [Data] = []
        while let end = rest.firstIndex(of: 0x0A) {
            let line = rest[rest.startIndex..<end]
            if !line.isEmpty { lines.append(Data(line)) }
            rest = Data(rest[rest.index(after: end)...])
        }
        if rest.count > Self.longest { rest = Data() }
        return lines
    }

    /// What came after the last line break.
    public mutating func finish() -> Data? {
        defer { rest = Data() }
        return rest.isEmpty ? nil : rest
    }
}
