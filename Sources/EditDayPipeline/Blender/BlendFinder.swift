import EditDayCore
import Foundation

public struct BlendMatch: Codable, Sendable, Equatable {
    public var path: String
    public var modified: Date
    /// Why it ranks where it does, e.g. `used by this project`, `opened recently`, `archived`.
    public var why: [String]
    public var score: Double
}

public struct BlendSearch: Codable, Sendable, Equatable {
    public var matches: [BlendMatch]
    /// The first two fit about equally well: ask which one is meant.
    public var close: Bool

    public var humanLines: [String] {
        guard !matches.isEmpty else { return ["no .blend file matches"] }
        let day = Date.FormatStyle(date: .numeric, time: .omitted, locale: Locale(identifier: "en_GB"))
        var lines = matches.prefix(8).enumerated().map { i, m in
            "\(i + 1). \(m.path)  (\(([m.modified.formatted(day)] + m.why).joined(separator: ", ")))"
        }
        if close { lines.append("the first ones fit about equally well: ask which is meant") }
        return lines
    }
}

/// Finds the model a request means: files this project used, then the Desktop, by name, use and age.
public struct BlendFinder: Sendable {
    public var roots: [URL]
    /// Blender's own lists of opened files, newest version first.
    public var recentLists: [URL]
    static let limit = 20

    public init(roots: [URL], recentLists: [URL]) { self.roots = roots; self.recentLists = recentLists }

    public init(paths: EditDayPaths) {
        roots = [paths.userHome.appendingPathComponent("Desktop", isDirectory: true)]
        let blender = paths.userHome.appendingPathComponent("Library/Application Support/Blender", isDirectory: true)
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: blender.path)) ?? []
        recentLists = versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { blender.appendingPathComponent("\($0)/config/recent-files.txt") }
    }

    /// Files matching every word of `query` (all files when it is empty), best first. `used` are files this project
    /// already renders from; `projectDir`'s `blender/` folder is searched too.
    public func find(_ query: String, projectDir: URL? = nil, used: [URL] = [], now: Date = Date()) -> BlendSearch {
        let opened = recentFiles()
        let own = projectDir.map { Self.files(in: $0.appendingPathComponent("blender", isDirectory: true)) } ?? []
        let inUse = Set(used.map(Self.key))
        var seen: Set<String> = [], matches: [BlendMatch] = []
        let words = Self.words(query)
        for url in used + own + opened + roots.flatMap(Self.files) {
            guard seen.insert(Self.key(url)).inserted, Self.isCandidate(url),
                  let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
                  var score = Self.fit(url, words) else { continue }
            var why: [String] = []
            if inUse.contains(Self.key(url)) { score += 6; why.append("used by this project") } else if own.contains(url) { score += 5; why.append("made for this project") }
            if let rank = opened.firstIndex(where: { Self.key($0) == Self.key(url) }) {
                score += rank < 5 ? 1.5 : 1
                why.append("opened recently")
            }
            let days = max(0, now.timeIntervalSince(modified) / 86_400)
            score += 1 / (1 + days / 60)
            if url.pathComponents.contains(where: { $0.lowercased() == "archive" }) { score -= 4; why.append("archived") }
            matches.append(BlendMatch(path: url.path, modified: modified, why: why, score: (score * 100).rounded() / 100))
        }
        matches.sort { $0.score != $1.score ? $0.score > $1.score : $0.modified > $1.modified }
        let close = matches.count > 1 && !words.isEmpty && matches[0].score - matches[1].score < 2
        return BlendSearch(matches: Array(matches.prefix(Self.limit)), close: close)
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// How well a path matches: its name counts most, then the folder it is in, then folders further up. Nil unless
    /// every word is somewhere. Spaces and dashes do not matter: "hey mac" finds `heymac` and `Hey-Mac/x`.
    static func fit(_ url: URL, _ words: [String]) -> Double? {
        guard !words.isEmpty else { return 0 }
        let plain = { (text: String) in Self.words(text).joined() }
        let name = plain(url.deletingPathExtension().lastPathComponent)
        let folders = url.deletingLastPathComponent().pathComponents.suffix(4).map(plain)
        // `omniframe6` is another version of `omniframe`, not a worse match.
        let wanted = words.joined()
        if name == wanted || (name.hasPrefix(wanted) && name.dropFirst(wanted.count).allSatisfy(\.isNumber)) { return 5 }
        var total = 0.0
        for word in words {
            if name.contains(word) { total += 4 } else if folders.last?.contains(word) == true { total += 3 } else if folders.contains(where: { $0.contains(word) }) {
                total += 2.5
            } else { return nil }
        }
        return total / Double(words.count)
    }

    static func files(in root: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [URL] = []
        for case let url as URL in walk {
            if (try? url.resourceValues(forKeys: Set(keys)))?.isDirectory == true {
                if isLibrary(url) || url.lastPathComponent == "node_modules" { walk.skipDescendants() }
            } else if url.pathExtension.lowercased() == "blend" { found.append(url) }
        }
        return found
    }

    /// A folder of downloaded materials or props, not somebody's own model.
    private static func isLibrary(_ folder: URL) -> Bool {
        let name = folder.lastPathComponent.lowercased()
        return ["materials", "models", "hdris"].contains(name) && folder.deletingLastPathComponent().lastPathComponent.lowercased() == "assets"
    }

    static func isCandidate(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "blend", url.lastPathComponent.lowercased() != "quit.blend" else { return false }
        var folder = url.deletingLastPathComponent()
        while folder.pathComponents.count > 1 {
            if isLibrary(folder) { return false }
            folder.deleteLastPathComponent()
        }
        return true
    }

    /// Files Blender opened, newest first, without the ones that are gone.
    func recentFiles() -> [URL] {
        var seen: Set<String> = []
        return recentLists.flatMap { list in
            ((try? String(contentsOf: list, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).map { URL(fileURLWithPath: String($0)) }
        }.filter { url in
            let temporary = ["/private/tmp/", "/tmp/", "/private/var/", "/var/"].contains { url.path.hasPrefix($0) }
                && !roots.contains { url.path.hasPrefix($0.path + "/") }
            return !temporary && FileManager.default.fileExists(atPath: url.path) && seen.insert(Self.key(url)).inserted
        }
    }

    private static func key(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased() }
}
