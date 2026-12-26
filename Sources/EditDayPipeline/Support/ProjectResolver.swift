import EditDayCore
import Foundation

/// Resolves which project directory a command operates on.
public enum ProjectResolver {
    /// Set for commands that must stay on one project whatever the user opens meanwhile (the chat in the app).
    public static let pin = "EDITDAY_PROJECT"

    /// `--project <path>` if given, else `$EDITDAY_PROJECT`, else the active project; otherwise `.noActiveProject`.
    public static func resolve(explicit: String?, paths: EditDayPaths,
                               environment: [String: String] = ProcessInfo.processInfo.environment) throws(PipelineError) -> URL {
        let explicit = explicit.flatMap { $0.isEmpty ? nil : $0 } ?? environment[pin]
        if let explicit, !explicit.isEmpty {
            let url = paths.expand(explicit)
            return URL(fileURLWithPath: url.path, isDirectory: true)
        }
        guard let active = try wrapStore({ () throws(StoreError) in try ActiveProject.load(paths: paths) }) else {
            throw .noActiveProject
        }
        return active.url
    }

    /// Lowercase, alphanumerics and single dashes. Nil if nothing remains.
    public static func slugify(_ name: String) -> String? {
        var out = ""
        var lastDash = true
        for scalar in name.lowercased().unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
                lastDash = false
            } else if !lastDash {
                out.append("-")
                lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? nil : out
    }
}
