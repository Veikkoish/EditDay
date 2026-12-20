import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

struct LocalMCPTests {
    func request(_ server: LocalMCPServer, id: Int = 1, method: String, params: JSONValue = [:]) async throws -> JSONValue {
        let value: JSONValue = ["jsonrpc": "2.0", "id": .int(Int64(id)), "method": .string(method), "params": params]
        let line = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        let response = try #require(await server.response(to: line))
        #expect(!response.contains("\n"))
        return try JSONDecoder().decode(JSONValue.self, from: Data(response.utf8))
    }
    func initialize(_ server: LocalMCPServer) async throws {
        let response = try await request(server, method: "initialize", params: [
            "protocolVersion": "2024-11-05", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]])
        #expect(response["result"]?["protocolVersion"]?.stringValue == "2024-11-05")
        #expect(await server.response(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    }
    func tool(_ server: LocalMCPServer, _ name: String, _ arguments: JSONValue = [:]) async throws -> JSONValue {
        try await request(server, method: "tools/call", params: ["name": .string(name), "arguments": arguments])
    }
    func output(_ response: JSONValue) throws -> JSONValue {
        let text = try #require(response["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        return try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    @Test func lifecycleSchemasAndProtocolErrors() async throws {
        let f = try SessionFixture()
        let server = LocalMCPServer(projectDir: f.dir, paths: f.sb.paths)
        let before = try await request(server, method: "tools/list")
        #expect(before["error"]?["code"]?.intValue == -32002)
        let invalid = try #require(await server.response(to: "{"))
        #expect(try JSONDecoder().decode(JSONValue.self, from: Data(invalid.utf8))["error"]?["code"]?.intValue == -32700)
        try await initialize(server)
        let tools = try await request(server, method: "tools/list")
        let schemas = try #require(tools["result"]?["tools"]?.arrayValue)
        #expect(schemas.count == LocalAgentTools.names.count)
        for schema in schemas {
            #expect(schema["inputSchema"]?["type"]?.stringValue == "object")
            #expect(schema["inputSchema"]?["properties"]?.objectValue != nil)
        }
        let unknown = try await tool(server, "publish")
        #expect(unknown["error"]?["code"]?.intValue == -32602)
        let method = try await request(server, method: "not-a-method")
        #expect(method["error"]?["code"]?.intValue == -32601)
    }

    @Test func editsAreStrictUndoableAndNotificationsNeverEdit() async throws {
        let f = try SessionFixture()
        let server = LocalMCPServer(projectDir: f.dir, paths: f.sb.paths)
        try await initialize(server)
        let state = try output(await tool(server, "status"))
        let args: JSONValue = ["version": try #require(state["version"]), "digest": try #require(state["digest"]),
            "wordsDigest": try #require(state["wordsDigest"]), "first": 2, "last": 2]
        let notification: JSONValue = ["jsonrpc": "2.0", "method": "tools/call", "params": ["name": "cut_words", "arguments": args]]
        #expect(await server.response(to: String(decoding: try JSONEncoder().encode(notification), as: UTF8.self)) == nil)
        #expect(try f.store.load().version == state["version"]?.intValue)
        let result = try await tool(server, "cut_words", args)
        #expect(result["result"]?["isError"]?.boolValue == false)
        let stale = try await tool(server, "restore_words", args)
        #expect(stale["result"]?["isError"]?.boolValue == true)
        let current = try output(await tool(server, "status"))
        let undo = try await tool(server, "undo", ["version": try #require(current["version"]), "digest": try #require(current["digest"])])
        #expect(undo["result"]?["isError"]?.boolValue == false)
        #expect(try f.store.load().cuts.isEmpty)
        #expect(AgentActivity.load(directory: f.dir) == nil)
        let missingBase = try await tool(server, "roughcut", ["apply": true])
        #expect(missingBase["result"]?["isError"]?.boolValue == true)
        let stalePlan = try await tool(server, "roughcut", ["apply": true, "version": try #require(state["version"]), "digest": try #require(state["digest"])])
        #expect(stalePlan["result"]?["isError"]?.boolValue == true)
        let bad = try await tool(server, "cut_words", ["first": 0])
        #expect(bad["result"]?["isError"]?.boolValue == true)
    }
    @Test func agentGraphicsUseTheEditableTransformTrack() async throws {
        let f = try SessionFixture()
        let server = LocalMCPServer(projectDir: f.dir, paths: f.sb.paths)
        try await initialize(server)
        var state = try output(await tool(server, "status"))
        func base(_ state: JSONValue) throws -> [String: JSONValue] {
            ["version": try #require(state["version"]), "digest": try #require(state["digest"])]
        }
        var args = try base(state)
        args["text"] = .string("Example")
        args["time"] = .number(1)
        let created = try await tool(server, "text_card", .object(args))
        #expect(created["result"]?["isError"]?.boolValue == false)
        let id = try #require(f.store.load().cutaways.last?.id)
        state = try output(await tool(server, "status"))
        args = try base(state)
        args["id"] = .string(id)
        args["keys"] = [
            ["time": 0, "transform": ["x": 0, "y": 0, "scale": 1, "opacity": 0], "interpolation": "linear"],
            ["time": 1, "transform": ["x": 0.2, "y": 0, "scale": 1.2, "opacity": 1], "interpolation": "smooth"]
        ]
        let result = try await tool(server, "overlay_keyframes", .object(args))
        #expect(result["result"]?["isError"]?.boolValue == false)
        #expect(try f.store.load().cutaways.last?.transformKeyframes?.count == 2)
        state = try output(await tool(server, "status"))
        args = try base(state)
        args["id"] = .string(id)
        args["transform"] = ["x": 0, "y": 0, "scale": 1, "opacity": 1]
        let staticEdit = try await tool(server, "overlay_transform", .object(args))
        #expect(staticEdit["result"]?["isError"]?.boolValue == true)
    }

}
