import EditDayCore
import Foundation
import Testing
@testable import EditDayServices

func makeTempHome() throws -> EditDayPaths {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return EditDayPaths(home: dir, userHome: dir)
}

let testPricing = Pricing(rates: ["openai.whisper-1": .init(unit: "minute", usd: 0.006)])

@Suite struct UsageLedgerTests {
    @Test func bundledPricingLoads() throws {
        let p = try Pricing.bundled()
        #expect(p.rate(for: "openai.whisper-1")?.usd == 0.006)
    }

    @Test func estimate() throws {
        let ledger = UsageLedger(paths: try makeTempHome(), config: Config(), pricing: testPricing)
        #expect(abs(ledger.estimate(service: "openai.whisper-1", units: 10) - 0.06) < 1e-9)
        #expect(ledger.estimate(service: "unknown", units: 10) == 0)
    }

    @Test func appendAndRead() throws {
        let paths = try makeTempHome()
        let ledger = UsageLedger(paths: paths, config: Config(), pricing: testPricing)
        try ledger.record(UsageEntry(project: "p", service: "openai.whisper-1", operation: "transcribe", units: 2, unit: "minute", estCostUSD: 0.012))
        try ledger.record(UsageEntry(service: "brave.search", operation: "q", units: 1, unit: "query", estCostUSD: 0.005))
        let all = try ledger.entries()
        #expect(all.count == 2)
        #expect(all[0].project == "p")
        #expect(all[1].project == nil)
        let text = try String(contentsOf: paths.usageFile, encoding: .utf8)
        #expect(text.split(separator: "\n").count == 2)
        #expect(text.contains("\"estCostUSD\""))
    }

    @Test func monthFilterAndMonthToDate() throws {
        let ledger = UsageLedger(paths: try makeTempHome(), config: Config(), pricing: testPricing)
        let iso = ISO8601DateFormatter()
        let old = try #require(iso.date(from: "2026-01-15T10:00:00Z"))
        let now = try #require(iso.date(from: "2026-02-10T10:00:00Z"))
        try ledger.record(UsageEntry(time: old, service: "openai.whisper-1", operation: "t", units: 1, unit: "minute", estCostUSD: 1))
        try ledger.record(UsageEntry(time: now, service: "openai.whisper-1", operation: "t", units: 1, unit: "minute", estCostUSD: 2))
        try ledger.record(UsageEntry(time: now, service: "brave.search", operation: "q", units: 1, unit: "query", estCostUSD: 0.5))
        #expect(try ledger.entries(month: "2026-01").count == 1)
        #expect(try ledger.entries(month: "2026-02").count == 2)
        #expect(try ledger.entries(month: "2025-12").isEmpty)
        #expect(try ledger.monthToDate(service: nil, now: now) == 2.5)
        #expect(try ledger.monthToDate(service: "openai", now: now) == 2)
        #expect(try ledger.monthToDate(service: "openai.whisper-1", now: now) == 2)
    }

    @Test func aLineCutShortByACrashDoesNotSwallowTheNext() throws {
        let paths = try makeTempHome()
        let ledger = UsageLedger(paths: paths, config: Config(), pricing: testPricing)
        try Data(#"{"service":"brave.sea"#.utf8).write(to: paths.usageFile)
        for _ in 0..<2 { try ledger.record(UsageEntry(service: "brave.search", operation: "q", units: 1, unit: "query", estCostUSD: 0.005)) }
        #expect(try ledger.entries().count == 2)
    }

    @Test func aBudgetCanBeUsedToTheLastCent() throws {
        let ledger = UsageLedger(paths: try makeTempHome(), config: Config(budgets: ["total": 0.3]), pricing: testPricing)
        for cost in [0.1, 0.1] { try ledger.record(UsageEntry(service: "brave.search", operation: "q", units: 1, unit: "query", estCostUSD: cost)) }
        try ledger.checkBudget(service: "brave.search", estimatedUSD: 0.1)
        #expect(throws: UsageError.self) { try ledger.checkBudget(service: "brave.search", estimatedUSD: 0.101) }
    }

    @Test func budgetCheck() throws {
        let config = Config(budgets: ["openai.whisper-1": 1.0, "total": 5.0])
        let ledger = UsageLedger(paths: try makeTempHome(), config: config, pricing: testPricing)
        try ledger.checkBudget(service: "openai.whisper-1", estimatedUSD: 0.5)
        try ledger.record(UsageEntry(service: "openai.whisper-1", operation: "t", units: 1, unit: "minute", estCostUSD: 0.8))
        #expect(throws: UsageError.self) { try ledger.checkBudget(service: "openai.whisper-1", estimatedUSD: 0.5) }
        // Unbudgeted service is only limited by "total".
        try ledger.checkBudget(service: "brave.search", estimatedUSD: 1)
        #expect(throws: UsageError.self) { try ledger.checkBudget(service: "brave.search", estimatedUSD: 4.5) }
    }

    @Test func providerPrefixBudget() throws {
        let ledger = UsageLedger(paths: try makeTempHome(), config: Config(budgets: ["openai": 0.1]), pricing: testPricing)
        #expect(throws: UsageError.self) { try ledger.checkBudget(service: "openai.whisper-1", estimatedUSD: 0.2) }
    }

    @Test func concurrentAppends() async throws {
        let paths = try makeTempHome()
        let ledger = UsageLedger(paths: paths, config: Config(), pricing: testPricing)
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<8 {
                group.addTask {
                    try? ledger.record(UsageEntry(project: "p\(i)", service: "s", operation: "o\(i)", units: 1, unit: "u", estCostUSD: 0.1))
                }
            }
        }
        let text = try String(contentsOf: paths.usageFile, encoding: .utf8)
        let lines = text.split(separator: "\n")
        #expect(lines.count == 8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for line in lines { _ = try decoder.decode(UsageEntry.self, from: Data(line.utf8)) }
        #expect(try ledger.entries().count == 8)
    }
}
