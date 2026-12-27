import Foundation

/// What a message used: the tokens and price Claude Code reports, and how long it took.
public struct AgentUsage: Codable, Sendable, Equatable {
    public var seconds: Double
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheWrite: Int
    /// Claude Code's own estimate in US dollars at API prices. With a subscription it is not billed.
    public var dollars: Double

    public init(seconds: Double = 0, input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, dollars: Double = 0) {
        self.seconds = seconds; self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
        self.dollars = dollars
    }

    public var tokens: Int { input + output + cacheRead + cacheWrite }

    public static func + (a: Self, b: Self) -> Self {
        Self(seconds: a.seconds + b.seconds, input: a.input + b.input, output: a.output + b.output, cacheRead: a.cacheRead + b.cacheRead,
             cacheWrite: a.cacheWrite + b.cacheWrite, dollars: a.dollars + b.dollars)
    }

    /// The `result` line; nil when it reports nothing. Tokens and price count from the start of the session,
    /// the time only this message.
    init?(result: [String: JSONValue]) {
        func whole(_ value: JSONValue?) -> Int { value?.doubleValue.flatMap { Int(exactly: $0.rounded()) } ?? 0 }
        guard let dollars = result["total_cost_usd"]?.doubleValue else { return nil }
        self.init(seconds: (result["duration_ms"]?.doubleValue ?? 0) / 1000, dollars: dollars)
        for model in (result["modelUsage"]?.objectValue ?? [:]).values.compactMap(\.objectValue) {
            input += whole(model["inputTokens"]); output += whole(model["outputTokens"])
            cacheRead += whole(model["cacheReadInputTokens"]); cacheWrite += whole(model["cacheCreationInputTokens"])
        }
    }

    /// What was added since `before`, the last total of the same session. A total that went down started again from nothing:
    /// older versions of Claude Code counted each message by itself.
    func since(_ before: AgentUsage?) -> AgentUsage {
        guard let before, tokens >= before.tokens, dollars >= before.dollars - 1e-9, input >= before.input, output >= before.output,
              cacheRead >= before.cacheRead, cacheWrite >= before.cacheWrite else { return self }
        return AgentUsage(seconds: seconds, input: input - before.input, output: output - before.output, cacheRead: cacheRead - before.cacheRead,
                          cacheWrite: cacheWrite - before.cacheWrite, dollars: max(0, dollars - before.dollars))
    }
}
