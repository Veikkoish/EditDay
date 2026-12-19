import EditDayCore
import Foundation
import Synchronization
import Testing
@testable import EditDayServices

/// Records requests and answers with a canned response or error. Never touches the network.
final class FakeTransport: HTTPTransport {
    private let state = Mutex<[URLRequest]>([])
    private let result: Result<HTTPResponse, SearchError>

    init(status: Int = 200, body: Data = Data(), retryAfter: String? = nil) {
        result = .success(HTTPResponse(status: status, body: body, retryAfter: retryAfter))
    }
    init(error: SearchError) { result = .failure(error) }

    var requests: [URLRequest] { state.withLock { $0 } }

    func send(_ request: URLRequest, maxBytes: Int) async throws(SearchError) -> HTTPResponse {
        state.withLock { $0.append(request) }
        let response = try result.get()
        if response.body.count > maxBytes { throw .tooLarge(maxBytes: maxBytes) }
        return response
    }
}

/// Temp home + project dir; secrets and ledger never see the real environment or home.
final class SearchSandbox {
    let root: URL
    let paths: EditDayPaths
    var projectDir: URL { root.appendingPathComponent("project", isDirectory: true) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("editday-search-\(UUID().uuidString)", isDirectory: true)
        paths = EditDayPaths(environment: ["HOME": root.path, "EDITDAY_HOME": root.appendingPathComponent(".editday").path])
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("project", isDirectory: true), withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func secrets(_ values: [String: String]) -> Secrets { Secrets(environment: values, paths: paths) }

    func ledger(budgets: [String: Double] = [:]) throws -> UsageLedger {
        var config = Config()
        config.budgets = budgets
        return UsageLedger(paths: paths, config: config, pricing: try Pricing.bundled())
    }

    func entries() throws -> [UsageEntry] { try ledger().entries() }
}

func searchFixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}
