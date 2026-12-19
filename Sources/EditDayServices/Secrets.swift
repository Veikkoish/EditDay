import EditDayCore
import Foundation

/// Resolves API keys from env, `$EDITDAY_HOME/.env`, then `EDITDAY_ENV_FILE`. Never exposes values except via `value(for:)`.
public struct Secrets: Sendable {
    /// ANTHROPIC_API_KEY is intentionally excluded (ADR 0008).
    public static let knownKeys = [
        "OPENAI_API_KEY", "BRAVE_API_KEY", "GIPHY_API_KEY", "PIXABAY_API_KEY", "FREESOUND_API_KEY", "JAMENDO_CLIENT_ID", "PEXELS_API_KEY",
        "YOUTUBE_CLIENT_SECRET_FILE",
        "META_APP_ID", "META_APP_SECRET", "META_CONFIG_ID", "TIKTOK_CLIENT_KEY", "TIKTOK_CLIENT_SECRET", "TIKTOK_SANDBOX_MESSAGE",
    ]

    public enum Source: String, Sendable, Equatable {
        case environment
        case homeEnv = "EDITDAY_HOME/.env"
        case envFile = "EDITDAY_ENV_FILE"
    }

    private let sources: [(Source, [String: String])]

    /// - Parameters:
    ///   - environment: injected process environment.
    ///   - paths: home resolution; defaults to `EditDayPaths(environment:)` (handles empty EDITDAY_HOME and `~`).
    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        paths: EditDayPaths? = nil
    ) {
        let home = (paths ?? EditDayPaths(environment: environment)).home
        var list: [(Source, [String: String])] = [(.environment, environment)]
        list.append((.homeEnv, Self.load(home.appendingPathComponent(".env"))))
        if let extra = environment["EDITDAY_ENV_FILE"], !extra.isEmpty {
            list.append((.envFile, Self.load(URL(fileURLWithPath: extra))))
        }
        self.sources = list
    }

    public func value(for key: String) -> String? {
        for (_, dict) in sources {
            if let v = dict[key], !v.isEmpty { return v }
        }
        return nil
    }

    public func source(for key: String) -> Source? {
        sources.first { $0.1[key].map { !$0.isEmpty } ?? false }?.0
    }

    /// Presence by name only; `source` is nil when the key is missing.
    public func presence(for keys: [String] = Secrets.knownKeys) -> [(key: String, source: Source?)] {
        keys.map { (key: $0, source: source(for: $0)) }
    }

    private static func load(_ url: URL) -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        return parse(text)
    }

    /// KEY=VALUE lines; `#` comments, optional `export `, single/double quotes, inline ` #` comments when unquoted.
    public static func parse(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            if key.isEmpty { continue }
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if let q = value.first, q == "\"" || q == "'" {
                let rest = value.dropFirst()
                if let end = rest.firstIndex(of: q) { value = String(rest[..<end]) } else { value = String(rest) }
            } else if let hash = value.range(of: " #") {
                value = String(value[..<hash.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            result[key] = value
        }
        return result
    }
}
