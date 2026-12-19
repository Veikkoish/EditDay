import EditDayCore
import Foundation

/// Project-bound MCP over newline-delimited stdio JSON-RPC (protocol 2024-11-05).
/// Reference: https://modelcontextprotocol.io/specification/2024-11-05/basic/transports
public actor LocalMCPServer {
    private let tools: LocalAgentTools
    private var initialized = false
    private var ready = false
    public init(projectDir: URL, paths: EditDayPaths) {
        tools = LocalAgentTools(projectDir: projectDir, paths: paths)
    }

    /// Nil for notifications. Never writes diagnostics to stdout.
    public func response(to line: String) async -> String? {
        let response = await handle(line)
        guard let response, let data = try? JSONEncoder().encode(response) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func handle(_ line: String) async -> JSONValue? {
        guard line.utf8.count <= 1_048_576,
              let value = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)) else {
            return error(id: .null, code: -32700, message: "Invalid JSON or message exceeds 1 MiB")
        }
        guard let request = value.objectValue, request["jsonrpc"]?.stringValue == "2.0",
              let method = request["method"]?.stringValue else {
            return error(id: .null, code: -32600, message: "Invalid JSON-RPC request")
        }
        let id = request["id"]
        if let id {
            guard id.stringValue != nil || id.intValue != nil else {
                return error(id: .null, code: -32600, message: "Request id must be a string or integer")
            }
        }
        if method == "notifications/initialized", id == nil, initialized { ready = true; return nil }
        guard let id else { return nil } // Notifications never execute tools or receive a response.
        let params = request["params"]?.objectValue ?? [:]
        switch method {
        case "initialize":
            guard !initialized, params["protocolVersion"]?.stringValue != nil,
                  params["capabilities"]?.objectValue != nil, params["clientInfo"]?.objectValue != nil else {
                return error(id: id, code: -32602, message: "Invalid or repeated initialization")
            }
            initialized = true
            return result(id: id, value: ["protocolVersion": "2024-11-05",
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "editday", "version": "1.0.0"]])
        case "ping": return result(id: id, value: [:])
        default: break
        }
        guard ready else { return error(id: id, code: -32002, message: "Initialize the server first") }
        switch method {
        case "tools/list": return result(id: id, value: ["tools": .array(LocalAgentTools.schemas)])
        case "tools/call":
            guard let name = params["name"]?.stringValue,
                  LocalAgentTools.names.contains(name),
                  params["arguments"] == nil || params["arguments"]?.objectValue != nil else {
                return error(id: id, code: -32602, message: "Unknown tool or invalid arguments")
            }
            do {
                let output = try await tools.call(name, arguments: params["arguments"]?.objectValue ?? [:])
                return result(id: id, value: ["content": [["type": "text", "text": .string(output)]], "isError": false])
            } catch {
                return result(id: id, value: ["content": [["type": "text", "text": .string(error.message)]], "isError": true])
            }
        default: return error(id: id, code: -32601, message: "Method not found")
        }
    }

    private func result(id: JSONValue, value: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "result": value]
    }
    private func error(id: JSONValue, code: Int, message: String) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .int(Int64(code)), "message": .string(message)]]
    }
}
