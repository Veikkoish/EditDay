import EditDayCore
import EditDayServices
import Foundation

public struct UsageReportSummary: Codable, Sendable, Equatable {
    public struct Line: Codable, Sendable, Equatable {
        public var service: String
        public var calls: Int
        public var units: Double
        public var unit: String
        public var estUSD: Double
    }
    public struct Budget: Codable, Sendable, Equatable {
        public var key: String
        public var limitUSD: Double
        public var spentUSD: Double
    }

    public var month: String
    public var services: [Line]
    public var totalUSD: Double
    public var budgets: [Budget]

    public var humanLines: [String] {
        var lines = ["usage \(month)"]
        if services.isEmpty { lines.append("  no usage recorded") }
        for s in services {
            lines.append("  \(s.service): \(s.calls) calls, \(Format.number(s.units, 2)) \(s.unit)s, ~$\(String(format: "%.4f", s.estUSD))")
        }
        lines.append("  total ~$\(String(format: "%.4f", totalUSD))")
        for b in budgets {
            lines.append("  budget \(b.key): $\(String(format: "%.2f", b.spentUSD)) of $\(String(format: "%.2f", b.limitUSD))")
        }
        return lines
    }
}

public struct UsageReport: Sendable {
    public var paths: EditDayPaths
    public var now: Date

    public init(paths: EditDayPaths, now: Date = Date()) { self.paths = paths; self.now = now }

    public func run(month: String? = nil) throws(PipelineError) -> UsageReportSummary {
        let monthString = month ?? Self.month(now)
        guard Self.isMonth(monthString) else { throw .user("invalid month '\(monthString)' (use YYYY-MM)") }
        let config = try wrapStore { () throws(StoreError) in try Config.load(paths: paths) }
        let ledger = UsageLedger(paths: paths, config: config, pricing: Pricing(rates: [:]))
        let entries: [UsageEntry]
        do { entries = try ledger.entries(month: monthString) } catch { throw .usage(error) }
        var order: [String] = []
        var lines: [String: UsageReportSummary.Line] = [:]
        for e in entries {
            if lines[e.service] == nil {
                order.append(e.service)
                lines[e.service] = .init(service: e.service, calls: 0, units: 0, unit: e.unit, estUSD: 0)
            }
            lines[e.service]?.calls += 1
            lines[e.service]?.units += e.units
            lines[e.service]?.estUSD += e.estCostUSD
        }
        let services = order.sorted().compactMap { lines[$0] }
        let budgets = config.budgets.keys.sorted().map { key -> UsageReportSummary.Budget in
            let spent = entries.filter { key == "total" || $0.service == key || $0.service.hasPrefix(key + ".") }
                .reduce(0) { $0 + $1.estCostUSD }
            return .init(key: key, limitUSD: config.budgets[key] ?? 0, spentUSD: spent)
        }
        return UsageReportSummary(
            month: monthString, services: services, totalUSD: entries.reduce(0) { $0 + $1.estCostUSD }, budgets: budgets)
    }

    static func month(_ date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let c = cal.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    static func isMonth(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 4, parts[1].count == 2, let m = Int(parts[1]), Int(parts[0]) != nil else { return false }
        return (1...12).contains(m)
    }
}
