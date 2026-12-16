import EditDayCore
import Foundation

/// Resolves which project directory a command operates on.
public enum ProjectResolver {
    /// `--project <path>` if given, else the active project; otherwise `.noActiveProject`.
    public static func resolve(explicit: String?, paths: EditDayPaths) throws(PipelineError) -> URL {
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
