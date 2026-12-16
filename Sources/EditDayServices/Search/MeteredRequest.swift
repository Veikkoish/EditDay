import Foundation

/// The single path every search API call takes: budget check → request → ledger entry on 2xx.
struct MeteredRequest: Sendable {
    static let userAgent = "EditDay/1.0"
    static let maxResponseBytes = 5_000_000

    var transport: any HTTPTransport
    var ledger: UsageLedger
    var project: String?
    /// Ledger / pricing key, e.g. `brave.search`.
    var service: String
    var unit: String
    /// Name used in error messages, e.g. `brave`.
    var name: String

    func get(_ base: String, query: [(String, String)], headers: [String: String] = [:]) async throws(SearchError) -> Data {
        guard var components = URLComponents(string: base) else { throw .badURL }
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        // URLComponents leaves "+" as is, which servers read as a space ("C++").
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw .badURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }

        let estimate = ledger.estimate(service: service, units: 1)
        do { try ledger.checkBudget(service: service, estimatedUSD: estimate) } catch { throw .ledger(error) }
        let response = try await transport.send(request, maxBytes: Self.maxResponseBytes)
        guard (200..<300).contains(response.status) else { throw .http(service: name, status: response.status) }
        // Billed once the API answers 2xx, so record before parsing.
        do {
            try ledger.record(UsageEntry(
                project: project, service: service, operation: "search", units: 1, unit: unit, estCostUSD: estimate))
        } catch { throw .ledger(error) }
        return response.body
    }

    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws(SearchError) -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw .decode(service: name) }
    }
}
