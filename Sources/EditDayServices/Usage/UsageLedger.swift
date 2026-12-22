import Darwin
import EditDayCore
import Foundation

public enum UsageError: Error, Equatable, Sendable {
    case io(path: String, message: String)
    case pricingUnreadable(message: String)
    /// `budgetKey` is the config budget that would be exceeded (service, provider prefix, or `total`).
    case budgetExceeded(service: String, budgetKey: String, limitUSD: Double, spentUSD: Double, estimatedUSD: Double)
}

/// One line of `<home>/usage.jsonl`.
public struct UsageEntry: Codable, Sendable, Equatable {
    public var time: Date
    public var project: String?
    public var service: String
    public var operation: String
    public var units: Double
    public var unit: String
    public var estCostUSD: Double

    public init(
        time: Date = Date(), project: String? = nil, service: String, operation: String,
        units: Double, unit: String, estCostUSD: Double
    ) {
        self.time = time; self.project = project; self.service = service; self.operation = operation
        self.units = units; self.unit = unit; self.estCostUSD = estCostUSD
    }

    /// `YYYY-MM` in UTC.
    public var month: String { UsageLedger.monthString(time) }
}

/// Append-only spend log with monthly budget checks. Safe across processes (flock on the log file).
public struct UsageLedger: Sendable {
    public let paths: EditDayPaths
    public let config: Config
    public let pricing: Pricing

    public init(paths: EditDayPaths, config: Config, pricing: Pricing) {
        self.paths = paths; self.config = config; self.pricing = pricing
    }

    /// Estimated USD for `units` of `service`; 0 when the service has no price.
    public func estimate(service: String, units: Double) -> Double {
        (pricing.rate(for: service)?.usd ?? 0) * units
    }

    /// Appends one JSON line: O_APPEND + flock(LOCK_EX) + single write + fsync.
    public func record(_ entry: UsageEntry) throws(UsageError) {
        let url = paths.usageFile
        var line: Data
        do { line = try Self.encoder().encode(entry) } catch {
            throw .io(path: url.path, message: "encode: \(error.localizedDescription)")
        }
        line.append(0x0A)
        do { try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true) } catch {
            throw .io(path: paths.home.path, message: error.localizedDescription)
        }
        let fd = open(url.path, O_RDWR | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw .io(path: url.path, message: String(cString: strerror(errno))) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw .io(path: url.path, message: String(cString: strerror(errno))) }
        defer { flock(fd, LOCK_UN) }
        // A line cut short by a crash must not swallow this one.
        let size = lseek(fd, 0, SEEK_END)
        var last: UInt8 = 0x0A
        if size > 0, pread(fd, &last, 1, size - 1) == 1, last != 0x0A { line.insert(0x0A, at: line.startIndex) }
        let ok = line.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var written = 0
            while written < raw.count {
                let n = write(fd, base + written, raw.count - written)
                if n < 0 { if errno == EINTR { continue }; return false }
                written += n
            }
            return true
        }
        guard ok else { throw .io(path: url.path, message: String(cString: strerror(errno))) }
        fsync(fd)
    }

    /// All entries, optionally only those in `month` (`YYYY-MM`, UTC). Malformed lines are skipped.
    public func entries(month: String? = nil) throws(UsageError) -> [UsageEntry] {
        let url = paths.usageFile
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw .io(path: url.path, message: error.localizedDescription)
        }
        let decoder = Self.decoder()
        var result: [UsageEntry] = []
        for slice in data.split(separator: 0x0A) where !slice.isEmpty {
            guard let entry = try? decoder.decode(UsageEntry.self, from: Data(slice)) else { continue }
            if let month, entry.month != month { continue }
            result.append(entry)
        }
        return result
    }

    /// Current-month (UTC) spend, for one service/provider prefix or everything when nil.
    public func monthToDate(service: String? = nil, now: Date = Date()) throws(UsageError) -> Double {
        try entries(month: Self.monthString(now))
            .filter { service == nil || Self.matches(budgetKey: service ?? "", service: $0.service) }
            .reduce(0) { $0 + $1.estCostUSD }
    }

    /// Throws `.budgetExceeded` if adding `estimatedUSD` would pass a monthly budget that applies to
    /// `service`: budget keys `service` itself, its provider prefix (`openai` for `openai.whisper-1`) or `total`.
    public func checkBudget(service: String, estimatedUSD: Double, now: Date = Date()) throws(UsageError) {
        for key in budgetKeys(for: service) {
            guard let limit = config.budgets[key] else { continue }
            let spent = try monthToDate(service: key == "total" ? nil : key, now: now)
            // Summed cents may land a hair over a limit they meet exactly.
            if spent + estimatedUSD > limit + 1e-9 {
                throw .budgetExceeded(
                    service: service, budgetKey: key, limitUSD: limit, spentUSD: spent, estimatedUSD: estimatedUSD)
            }
        }
    }

    private func budgetKeys(for service: String) -> [String] {
        var keys = [service]
        if let dot = service.firstIndex(of: ".") { keys.append(String(service[..<dot])) }
        keys.append("total")
        return keys
    }

    static func matches(budgetKey: String, service: String) -> Bool {
        service == budgetKey || service.hasPrefix(budgetKey + ".")
    }

    static func monthString(_ date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let c = cal.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
