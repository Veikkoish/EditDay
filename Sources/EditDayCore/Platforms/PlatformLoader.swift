import Foundation

public enum PlatformError: Error, Sendable, Equatable {
    case notFound(String)
    case invalid(String, String)
}

/// Loads the bundled `Resources/platforms/<id>.json` files.
public enum PlatformLoader {
    public static func load(_ id: Platform.ID) throws(PlatformError) -> Platform {
        guard let url = Bundle.module.url(forResource: id.rawValue, withExtension: "json", subdirectory: "platforms") else {
            throw .notFound(id.rawValue)
        }
        let platform: Platform
        do {
            platform = try JSONDecoder().decode(Platform.self, from: Data(contentsOf: url))
        } catch {
            throw .invalid(id.rawValue, String(describing: error))
        }
        guard platform.id == id else { throw .invalid(id.rawValue, "file declares id \(platform.id.rawValue)") }
        return platform
    }

    /// All platforms in `Platform.ID.allCases` order.
    public static func loadAll() throws(PlatformError) -> [Platform] {
        var all: [Platform] = []
        for id in Platform.ID.allCases { all.append(try load(id)) }
        return all
    }
}
