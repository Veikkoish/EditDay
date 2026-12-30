import EditDayCore
import Foundation

/// The user's folder of sound effects. What was found on the web once is kept there with a note on where it came from, so it is
/// there again without asking anybody. Files the user puts there are never changed.
public struct SoundFiles: Sendable {
    public struct File: Sendable, Equatable, Identifiable {
        public var url: URL
        public var source: AssetSource?
        public var id: String { url.path }
        public var title: String { url.deletingPathExtension().lastPathComponent }
    }

    static let extensions: Set<String> = ["mp3", "wav", "m4a", "aac", "flac", "aiff", "aif", "caf"]
    static let maxBytes = 15_000_000
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    /// Files whose name, folder inside the library or search words hold every word of `query`; all for an empty one.
    public func search(_ query: String) -> [File] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        let root = folder.standardizedFileURL.path
        var found: [File] = []
        for case let url as URL in files {
            guard Self.extensions.contains(url.pathExtension.lowercased()), let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let source = AssetSource.load(for: url), path = url.standardizedFileURL.path
            let inside = path.hasPrefix(root) ? String(path.dropFirst(root.count)) : url.lastPathComponent
            let text = (inside + " " + (source?.query ?? "")).lowercased()
            if terms.allSatisfy(text.contains) { found.append(File(url: url, source: source)) }
        }
        return found.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }

    /// The file a found sound was kept as.
    public func file(of sound: SoundCandidate) -> URL? {
        search(Self.mark(sound)).first { $0.title.hasSuffix(Self.mark(sound)) }?.url
    }

    /// Loads a found sound into the folder; one that is there already is not loaded again.
    public func keep(_ sound: SoundCandidate, query: String, client: any SoundSearchClient, transport: any HTTPTransport,
                     now: Date = Date()) async throws(SearchError) -> URL {
        if let there = file(of: sound) { return there }
        guard LotsOfSoundsClient.isSafe(sound.id) else { throw .badURL }
        var request = URLRequest(url: try await client.file(of: sound))
        request.timeoutInterval = 60
        request.setValue(MeteredRequest.userAgent, forHTTPHeaderField: "User-Agent")
        let response = try await transport.send(request, maxBytes: Self.maxBytes)
        guard (200..<300).contains(response.status) else { throw .http(service: "download", status: response.status) }
        guard let type = Self.sniff(response.body) else { throw .notSound }
        guard !Task.isCancelled else { throw .cancelled }
        let url = folder.appendingPathComponent("\(Self.fileName(sound.title)) \(Self.mark(sound)).\(type)")
        // The address of the file runs out and holds a signature, so the page is noted instead.
        let source = AssetSource(service: sound.service, url: sound.url.map(AssetDownloader.withoutSecrets), pageURL: sound.pageURL,
                                 license: sound.license, query: query, fetched: now)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
            try encoder.encode(source).write(to: AssetSource.sidecarURL(for: url), options: .atomic)
            try response.body.write(to: url, options: .atomic)
        } catch { throw .io("cannot keep the sound in \(folder.path): \(error.localizedDescription)") }
        return url
    }

    private static func mark(_ sound: SoundCandidate) -> String { "(\(sound.id))" }

    /// Letters, digits and spaces of a title from the web.
    static func fileName(_ title: String) -> String {
        let clean = title.map { $0.isLetter || $0.isNumber ? $0 : " " }
        let name = String(clean).split(separator: " ").joined(separator: " ").prefix(60)
        return name.isEmpty ? "Sound" : String(name)
    }

    /// File type from the first bytes: names and headers from the web are not trusted. Only what the Mac can play.
    static func sniff(_ data: Data) -> String? {
        let b = [UInt8](data.prefix(12))
        guard b.count == 12 else { return nil }
        func has(_ text: String, at offset: Int = 0) -> Bool { Array(b[offset..<offset + text.utf8.count]) == Array(text.utf8) }
        if has("ID3") || (b[0] == 0xFF && b[1] & 0xE0 == 0xE0 && b[1] & 0x06 != 0) { return "mp3" }
        if has("RIFF"), has("WAVE", at: 8) { return "wav" }
        if has("FORM"), has("AIF", at: 8) { return "aiff" }
        if has("fLaC") { return "flac" }
        if has("ftypM4A", at: 4) { return "m4a" }
        return nil
    }
}
