import Foundation

/// Per-unit price table from `pricing.json`. Keys are `<provider>.<operation>` (e.g. `openai.whisper-1`).
/// Human-editable shape: `{ "openai.whisper-1": { "unit": "minute", "usd": 0.006 } }`.
public struct Pricing: Sendable, Equatable {
    public struct Rate: Codable, Sendable, Equatable {
        public var unit: String
        public var usd: Double
        public init(unit: String, usd: Double) { self.unit = unit; self.usd = usd }
    }

    public var rates: [String: Rate]

    public init(rates: [String: Rate] = [:]) { self.rates = rates }

    /// Loads the bundled `pricing.json`.
    public static func bundled() throws(UsageError) -> Pricing {
        guard let url = Bundle.module.url(forResource: "pricing", withExtension: "json") else {
            throw .pricingUnreadable(message: "pricing.json missing from bundle")
        }
        return try load(from: url)
    }

    public static func load(from url: URL) throws(UsageError) -> Pricing {
        do {
            let data = try Data(contentsOf: url)
            return Pricing(rates: try JSONDecoder().decode([String: Rate].self, from: data))
        } catch {
            throw .pricingUnreadable(message: "\(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    public func rate(for service: String) -> Rate? { rates[service] }
}
