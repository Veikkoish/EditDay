import EditDayCore
import EditDayMedia
import EditDayServices
import Foundation

/// A sound effect to choose: a file of the user's folder, or one on the web that is not there yet.
public struct SoundResult: Codable, Sendable, Equatable, Identifiable {
    public var title: String
    /// 0 when not known.
    public var seconds: Double
    /// Set when it is in the folder.
    public var path: String?
    public var candidate: SoundCandidate?

    public init(title: String, seconds: Double, path: String? = nil, candidate: SoundCandidate? = nil) {
        self.title = title; self.seconds = seconds; self.path = path; self.candidate = candidate
    }

    public var id: String { path ?? candidate.map { "\($0.service):\($0.id)" } ?? title }
    public var file: URL? { path.map { URL(fileURLWithPath: $0) } }
    /// Where it is, in words.
    public var place: String { path != nil ? "in your folder" : "web, \(candidate?.license ?? "license unknown")" }
}

public struct SoundSearchSummary: Codable, Sendable, Equatable {
    public var query: String
    public var kind: SoundEffectKind?
    public var results: [SoundResult]
    /// Why the web gave nothing.
    public var note: String?

    public var humanLines: [String] {
        var lines = results.prefix(26).enumerated().map { i, sound in
            "\(i + 1). \(sound.title.prefix(60))\(sound.seconds > 0 ? "  \(Format.number(sound.seconds)) s" : "")  \(sound.place)"
        }
        if lines.isEmpty { lines = ["no sounds for \"\(query)\"; try one short word"] } else { lines.append("put one on the timeline with: eday sfx add <n> --at <seconds>") }
        if let note { lines.append("note: " + note) }
        return lines
    }
}

/// Finds sound effects: in the user's folder first, then on the web without a key. Whatever is used is kept in the folder.
public struct SoundEffects: Sendable {
    static let file = "derived/sounds.json"

    private let paths: EditDayPaths
    private let transport: any HTTPTransport

    public init(paths: EditDayPaths = EditDayPaths()) { self.init(paths: paths, transport: URLSessionTransport()) }

    init(paths: EditDayPaths, transport: any HTTPTransport) { self.paths = paths; self.transport = transport }

    public func folder() throws(PipelineError) -> URL { try config().soundEffectsURL(paths: paths) }

    /// `text` is a kind (`whoosh`) or any words.
    public func search(_ text: String, web: Bool = true, limit: Int = 12) async throws(PipelineError) -> SoundSearchSummary {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines), kind = SoundEffectKind(named: text)
        guard (1...30).contains(limit) else { throw .user("--limit must be between 1 and 30") }
        guard !text.isEmpty || !web else { throw .user("say which sound to look for") }
        let files = try SoundFiles(folder: folder())
        var results = local(kind, text, files), note: String?
        if web {
            let (found, problem) = try await online(kind, text)
            note = found.isEmpty ? problem : nil
            // Those that were kept are in the first list.
            results += found.filter { files.file(of: $0) == nil }.map { SoundResult(title: $0.title, seconds: $0.seconds, candidate: $0) }
        }
        return SoundSearchSummary(query: text, kind: kind, results: Array(results.prefix(limit)), note: note)
    }

    /// As `search`, and remembers the numbers for `eday sfx add <n>`.
    public func search(_ text: String, web: Bool, limit: Int, projectDir: URL) async throws(PipelineError) -> SoundSearchSummary {
        let found = try await search(text, web: web, limit: limit)
        try TranscriptFiles.write(found, to: projectDir.appendingPathComponent(Self.file))
        return found
    }

    /// The file of a result; one from the web is loaded into the folder first.
    public func file(of sound: SoundResult, query: String) async throws(PipelineError) -> URL {
        if let file = sound.file {
            guard FileManager.default.fileExists(atPath: file.path) else { throw .user("\(file.lastPathComponent) is no longer in the folder; search again") }
            return file
        }
        guard let candidate = sound.candidate else { throw .user("this sound has no file") }
        let client = try client(candidate.service), files = SoundFiles(folder: try folder())
        do throws(SearchError) {
            return try await files.keep(candidate, query: query, client: client, transport: transport)
        } catch { throw AssetSearch.map(error) }
    }

    /// Where a result can be listened to without keeping it.
    public func listen(to sound: SoundResult) async throws(PipelineError) -> URL {
        if let file = sound.file { return file }
        guard let candidate = sound.candidate else { throw .user("this sound has no file") }
        let client = try client(candidate.service)
        do throws(SearchError) { return try await client.file(of: candidate) } catch { throw AssetSearch.map(error) }
    }

    /// What `eday sfx add` names: a number of the last search, a kind, or words. Returns the file and the kind it is used as.
    func resolve(_ text: String, as named: String?, projectDir: URL) async throws(PipelineError) -> (file: URL, kind: String) {
        let kind = named.map { SoundEffectKind(named: $0)?.rawValue ?? $0 }
        if let n = Int(text) {
            let url = projectDir.appendingPathComponent(Self.file)
            guard FileManager.default.fileExists(atPath: url.path) else { throw .user("no search results; run eday sfx search first") }
            let saved = try TranscriptFiles.read(SoundSearchSummary.self, url)
            guard n >= 1, n <= saved.results.count else { throw .user("pick a result from 1 to \(saved.results.count)") }
            let sound = saved.results[n - 1]
            return (try await file(of: sound, query: saved.kind?.query ?? saved.query), kind ?? saved.kind?.rawValue ?? Self.guess(sound.title))
        }
        if let wanted = SoundEffectKind(named: text) { return (try await pick(wanted, called: text), kind ?? wanted.rawValue) }
        var found = try await search(text, web: false)
        if found.results.isEmpty { found = try await search(text) }
        guard let sound = found.results.first else { throw .user((["no sound for \"\(text)\""] + [found.note].compactMap(\.self)).joined(separator: ": ")) }
        return (try await file(of: sound, query: text), kind ?? Self.guess(text + " " + sound.title))
    }

    /// The same sound for a kind every time: from the folder, the user's own files first, else the best one on the web.
    /// A narrower word (`bell` for a chime) is looked for on the web before another sound of the kind is taken from the folder.
    func pick(_ kind: SoundEffectKind, called text: String? = nil) async throws(PipelineError) -> URL {
        let text = text ?? kind.rawValue, mine = local(kind, text, SoundFiles(folder: try folder()))
        if let best = mine.first, let file = best.file, !Self.isNarrower(text, kind) || Self.names(best.title, text) { return file }
        let (found, problem) = try await online(kind, text)
        var failure = problem
        for candidate in found.prefix(3) {
            do throws(PipelineError) {
                let file = try await file(of: SoundResult(title: candidate.title, seconds: candidate.seconds, candidate: candidate), query: kind.query)
                return file
            } catch { failure = error.message }
        }
        if let other = mine.first?.file { return other }
        throw .user("no \(kind.rawValue) found\(failure.map { ": \($0)" } ?? ""). Put one in \(try folder().path)")
    }

    static func guess(_ text: String) -> String {
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        return SoundEffectKind.allCases.first { kind in words.contains { kind.names.contains($0) } }?.rawValue ?? "sound"
    }

    /// Whether the title holds every word.
    static func names(_ title: String, _ text: String) -> Bool {
        text.lowercased().split(whereSeparator: \.isWhitespace).allSatisfy(title.lowercased().contains)
    }

    /// The same order, but titles that hold every word come first.
    static func exactFirst<Sound>(_ found: [Sound], _ text: String, title: (Sound) -> String) -> [Sound] {
        found.filter { names(title($0), text) } + found.filter { !names(title($0), text) }
    }

    /// Whether `text` is another word for the kind, which says more than the kind does.
    static func isNarrower(_ text: String, _ kind: SoundEffectKind) -> Bool {
        text.trimmingCharacters(in: .whitespaces).lowercased() != kind.rawValue
    }

    // MARK: - Sources

    private func local(_ kind: SoundEffectKind?, _ text: String, _ files: SoundFiles) -> [SoundResult] {
        func result(_ file: SoundFiles.File) -> SoundResult {
            SoundResult(title: file.title, seconds: MediaProbe.audioDuration(file.url) ?? 0, path: file.url.path)
        }
        guard let kind else { return files.search(text).map(result) }
        var seen = Set<String>()
        let all = ([kind.query] + kind.names).flatMap(files.search).filter { seen.insert($0.id).inserted }
        let ranked = { (some: [SoundFiles.File]) in kind.ranked(some.map(result), title: \.title, seconds: \.seconds) }
        let ordered = ranked(all.filter { $0.source == nil }) + ranked(all.filter { $0.source != nil })
        return Self.isNarrower(text, kind) ? Self.exactFirst(ordered, text, title: \.title) : ordered
    }

    /// The best first. Another word for a kind is searched as typed; the kind's own words help when it finds nothing.
    private func online(_ kind: SoundEffectKind?, _ text: String) async throws(PipelineError) -> (found: [SoundCandidate], problem: String?) {
        guard let kind else {
            let (found, problem) = try await online(text)
            return (Self.exactFirst(found, text, title: \.title), problem)
        }
        guard Self.isNarrower(text, kind) else {
            let (found, problem) = try await online(kind.query)
            return (kind.ranked(found, title: \.title, seconds: \.seconds), problem)
        }
        var (found, problem) = try await online(text)
        if found.isEmpty, problem == nil { (found, problem) = try await online(kind.query) }
        return (Self.exactFirst(kind.ranked(found, title: \.title, seconds: \.seconds), text, title: \.title), problem)
    }

    /// The second service is only asked when the first has nothing, since it answers few searches a day.
    private func online(_ query: String) async throws(PipelineError) -> (found: [SoundCandidate], problem: String?) {
        var problem: String?
        for service in [LotsOfSoundsClient.service, OpenverseSoundClient.service] {
            let client = try client(service)
            do throws(SearchError) {
                let found = try await client.search(query, limit: 12).filter { $0.seconds <= EffectMeter.maxSeconds }
                if !found.isEmpty { return (found, nil) }
            } catch {
                if error == .cancelled || error == .offline { return ([], error.message) }
                problem = error.message
            }
        }
        return ([], problem)
    }

    private func client(_ service: String) throws(PipelineError) -> any SoundSearchClient {
        let ledger: UsageLedger
        do { ledger = UsageLedger(paths: paths, config: try config(), pricing: try Pricing.bundled()) } catch let error as PipelineError { throw error } catch {
            throw .user("cannot load pricing.json: \(error)")
        }
        return service == OpenverseSoundClient.service ? OpenverseSoundClient(ledger: ledger, project: nil, transport: transport)
            : LotsOfSoundsClient(ledger: ledger, project: nil, transport: transport)
    }

    private func config() throws(PipelineError) -> Config { try wrapStore { () throws(StoreError) in try Config.load(paths: paths) } }
}
