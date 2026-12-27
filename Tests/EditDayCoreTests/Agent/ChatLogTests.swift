import Foundation
import Testing
@testable import EditDayCore

@Suite struct ChatLogTests {
    private func parse(_ json: String) -> [AgentEvent] { AgentEvent.parse(Data(json.utf8)) }

    @Test func linesBecomeEvents() {
        #expect(parse(#"{"type":"system","subtype":"init","session_id":"s1","model":"opus"}"#) == [.started(session: "s1", model: "opus")])
        #expect(parse(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hi"}}}"#) == [.writing("Hi")])
        let use = #"{"type":"tool_use","id":"t","name":"Bash","input":{"command":"eday undo"}}"#
        #expect(parse(#"{"type":"assistant","message":{"content":[{"type":"text","text":"Hi."},{"type":"thinking","thinking":"x"},\#(use)]}}"#)
            == [.said("Hi."), .using(id: "t", tool: "Bash", input: ["command": "eday undo"])])
        #expect(parse(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t","is_error":true,"content":[{"type":"text","text":"no"}]}]}}"#)
            == [.used(id: "t", output: "no", failed: true)])
        #expect(parse(#"{"type":"user","message":{"content":"plain"}}"#).isEmpty)
        #expect(parse(#"{"type":"control_request","request_id":"r","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"ls"},"decision_reason":"why"}}"#)
            == [.asks(request: "r", tool: "Bash", input: ["command": "ls"], reason: "why")])
        #expect(parse(#"{"type":"control_request","request_id":"r","request":{"subtype":"elicitation"}}"#) == [.wants(request: "r", what: "elicitation")])
        #expect(parse(#"{"type":"control_cancel_request","request_id":"r"}"#) == [.withdrew(request: "r")])
        #expect(parse(#"{"type":"result","subtype":"success","is_error":false,"result":"Hi."}"#) == [.finished(problem: nil)])
        #expect(parse(#"{"type":"result","subtype":"success","is_error":true,"result":"Not logged in"}"#) == [.finished(problem: "Not logged in")])
        #expect(parse(#"{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["bad"]}"#) == [.finished(problem: "bad")])
        // Helpers' words are not the answer; unknown things say nothing.
        #expect(parse(#"{"type":"assistant","parent_tool_use_id":"t","message":{"content":[{"type":"text","text":"inner"}]}}"#).isEmpty)
        for line in ["", "warning: x", "[]", #"{"type":"rate_limit_event"}"#, #"{"type":7}"#] { #expect(parse(line).isEmpty) }
    }

    @Test func whatIsSentIsOneLineEach() throws {
        for message in [AgentMessage.hello(request: "1"), .say("two\nlines"), .answer(request: "r", input: ["command": "a\nb"], refusal: nil),
                        .answer(request: "r", input: .null, refusal: "no"), .cannot(request: "r", what: "x"), .interrupt(request: "2")] {
            #expect(message.line.filter { $0 == 0x0A }.count == 1 && message.line.last == 0x0A)
        }
        let allow = try JSONDecoder().decode(JSONValue.self, from: AgentMessage.answer(request: "r", input: ["command": "ls"], refusal: nil).line)
        #expect(allow == ["type": "control_response",
                          "response": ["subtype": "success", "request_id": "r",
                                       "response": ["behavior": "allow", "updatedInput": ["command": "ls"]]]])
    }

    @Test func linesAreCutWhereverTheOutputBreaks() {
        let text = Data("{\"a\":\"ä€😀\"}\n\n{\"b\":1}\nrest".utf8)
        for size in 1...7 {
            var splitter = LineSplitter(), lines: [Data] = []
            for start in stride(from: 0, to: text.count, by: size) { lines += splitter.add(text[start..<min(text.count, start + size)]) }
            #expect(lines.map { String(decoding: $0, as: UTF8.self) } == ["{\"a\":\"ä€😀\"}", "{\"b\":1}"])
            #expect(splitter.finish() == Data("rest".utf8) && splitter.finish() == nil)
        }
    }

    @Test func aTurnReadsLikeAConversation() throws {
        var log = ChatLog()
        log.say("make it red")
        for event: AgentEvent in [.started(session: "s", model: nil), .writing("I will"), .writing(" look"), .said("I will look."),
                                  .using(id: "t1", tool: "Bash", input: ["command": "eday set c1 color=red", "description": "Makes it red"])] { log.apply(event) }
        let asked = log.ask(tool: "Bash", input: ["command": "eday set c1 color=red", "description": "Makes it red"], why: "Because")
        #expect(asked == "t1" && log.entries.last?.state == .asking && log.entries.last?.question == "Because")
        log.answered(asked, allowed: true)
        log.apply(.used(id: "t1", output: "", failed: false))
        log.add([.init(version: 5, summary: "red")], to: "t1")
        log.apply(.writing("Done"))
        log.apply(.finished(problem: nil))
        #expect(log.entries.map(\.role) == [.user, .agent, .step, .agent] && log.entries.map(\.text) == ["make it red", "I will look.", "Makes it red", "Done"])
        #expect(log.entries[2].state == .done && log.entries[2].edits?.first?.version == 5)
        // Refused stays refused although its result is an error.
        let other = log.ask(tool: "WebSearch", input: ["query": "x"], why: "web")
        log.answered(other, allowed: false)
        log.apply(.used(id: other, output: "", failed: true))
        #expect(log.entries.last?.state == .refused)
        log.apply(.using(id: "t9", tool: "Read", input: ["file_path": "/a/b.md"]))
        log.apply(.finished(problem: "It broke."))
        #expect(log.entries.suffix(2).map(\.text) == ["Reads b.md", "It broke."] && log.entries.dropLast().last?.state == .failed)
        #expect(log.recap() == "User: make it red\nYou: I will look.\nYou: Done")
    }

    @Test func aLongConversationIsKeptWhole() {
        var log = ChatLog()
        for n in 0..<900 { log.say("\(n) " + String(repeating: "x", count: 50)) }
        #expect(log.entries.count == 900 && log.entries.first?.text.hasPrefix("0 ") == true)
        #expect((log.recap()?.count ?? 0) < 6200)
    }

    /// A message that failed before anything was asked reports nothing; the total of the session goes on.
    @Test func aFailedMessageWithoutCostIsNotATotal() {
        var log = ChatLog()
        for (subtype, dollars) in [("success", 0.5), ("error_during_execution", 0), ("success", 0.75)] {
            log.apply(.started(session: "a", model: nil))
            for event in parse(#"{"type":"result","subtype":"\#(subtype)","is_error":\#(dollars == 0),"duration_ms":10,"total_cost_usd":\#(dollars)}"#) { log.apply(event) }
        }
        #expect(log.usage?.dollars == 0.75)
        #expect(log.entries.compactMap(\.usage).count == 2)
        // One that failed later was paid for.
        for event in parse(#"{"type":"result","subtype":"error_max_turns","is_error":true,"duration_ms":10,"total_cost_usd":1}"#) { log.apply(event) }
        #expect(log.usage?.dollars == 1)
    }

    /// Claude Code reports the total of the session, also after going on with it.
    @Test func aMessageCostsWhatItAdded() {
        func result(_ dollars: Double, _ output: Int, _ ms: Int) -> [AgentEvent] {
            parse(#"{"type":"result","subtype":"success","is_error":false,"duration_ms":\#(ms),"total_cost_usd":\#(dollars),"modelUsage":{"#
                + #""opus":{"inputTokens":10,"outputTokens":\#(output),"cacheReadInputTokens":100,"cacheCreationInputTokens":5,"costUSD":1},"haiku":{"inputTokens":1}}}"#)
        }
        var log = ChatLog()
        func run(_ session: String, _ events: [AgentEvent]) -> AgentUsage? {
            for event in [.started(session: session, model: nil)] + events { log.apply(event) }
            return log.entries.last?.usage
        }
        #expect(run("a", result(0.5, 20, 4000)) == AgentUsage(seconds: 4, input: 11, output: 20, cacheRead: 100, cacheWrite: 5, dollars: 0.5))
        #expect(run("a", result(0.75, 50, 2000)) == AgentUsage(seconds: 2, output: 30, dollars: 0.25))
        // A new session, and a version that counts each message by itself.
        #expect(run("b", result(0.1, 7, 1000))?.dollars == 0.1)
        #expect(run("b", result(0.05, 3, 1000))?.dollars == 0.05)
        #expect(abs((log.usage?.dollars ?? 0) - 0.9) < 1e-9 && log.usage?.seconds == 8)
    }
}
