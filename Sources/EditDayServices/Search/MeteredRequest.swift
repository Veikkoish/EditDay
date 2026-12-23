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
        guard !Task.isCancelled else { throw .cancelled }
        let response: HTTPResponse
        do { response = try await transport.send(request, maxBytes: Self.maxResponseBytes) } catch {
            // The service may bill what it was asked although nobody waited for the answer.
            if estimate > 0, error == .cancelled || error == .timedOut { try record(estimate) }
            throw error
        }
        if response.status == 429 {
            let seconds = response.retryAfter.flatMap(Self.retrySeconds) ?? 60
            throw .rateLimited(service: name.capitalized, minutes: max(1, Int(ceil(min(seconds, 86_400) / 60))))
        }
        guard (200..<300).contains(response.status) else { throw .http(service: name, status: response.status) }
        // Billed once the API answers 2xx, so record before parsing.
        try record(estimate)
        return response.body
    }

    private func record(_ cost: Double) throws(SearchError) {
        do {
            try ledger.record(UsageEntry(project: project, service: service, operation: "search", units: 1, unit: unit, estCostUSD: cost))
        } catch { throw .ledger(error) }
    }

    static func retrySeconds(_ value: String) -> Double? {
        if let seconds = Double(value), seconds.isFinite, seconds >= 0 { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSinceNow) }
    }

    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws(SearchError) -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw .decode(service: name) }
    }
}
