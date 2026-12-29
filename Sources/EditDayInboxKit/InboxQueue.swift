import Foundation

/// One photo or video on its way from the phone.
public struct InboxJob: Codable, Sendable, Equatable, Identifiable {
    /// new: waits for a project. sending: until the server has all of it for good. sent: the copy on the phone is gone, the original is not.
    public enum State: String, Codable, Sendable { case new, sending, sent }
    public var id: String
    public var name: String
    public var kind: InboxKind
    public var size: Int
    public var added: Date
    public var state: State = .new
    /// The project on the Mac, or one that the Mac shall make.
    public var project: InboxProject?
    public var wanted = false
    public var sha256: String?
    /// 0…1, for the bar.
    public var done = 0.0
    var parts: Int?
    public var problem: String?
    /// How often the whole file came out wrong.
    public var wrong = 0
    /// The Mac has it (nil = not known to).
    public var arrived: Bool?
    /// Keeps the order in which things were picked.
    var place: Int { max(0, Int(added.timeIntervalSince1970 * 1000)) }

    public init(id: String, name: String, kind: InboxKind, size: Int, added: Date, state: State = .new) {
        self.id = id; self.name = name; self.kind = kind; self.size = size; self.added = added; self.state = state
    }
}

/// Files waiting on the phone, each in a folder of its own that both the app and the share extension can reach. The extension only adds.
public struct InboxQueue: Sendable {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    private func home(_ id: String) -> URL { folder.appendingPathComponent(id, isDirectory: true) }
    public func file(_ job: InboxJob) -> URL { home(job.id).appendingPathComponent("media") }
    func part(_ one: InboxUploads.Try) -> URL { home(one.part.job).appendingPathComponent(Self.name(one)) }
    private static func name(_ one: InboxUploads.Try) -> String { "part-\(one.part.number)-\(one.tag)" }

    /// A small picture of it, made by the app.
    public func thumbnail(_ job: InboxJob) -> URL { home(job.id).appendingPathComponent("thumbnail.jpg") }

    /// Copies `file`; the note about it is written last, so a copy cut short is never seen. `hashing` reads it at once, so that later nothing
    /// slow stands between Send and the first byte.
    @discardableResult
    public func add(_ file: URL, name: String? = nil, now: Date = Date(), hashing: Bool = false) throws(InboxError) -> InboxJob {
        let name = InboxFile.safeName(name ?? file.lastPathComponent)
        guard let kind = InboxFile.kind(ofName: name) else { throw .file("EditDay does not take this kind of file: \(name)") }
        guard let size = InboxFile.size(file), size > 0 else { throw .file("\(name) cannot be read.") }
        var job = InboxJob(id: UUID().uuidString.lowercased(), name: name, kind: kind, size: size, added: now)
        do {
            try FileManager.default.createDirectory(at: home(job.id), withIntermediateDirectories: true)
            // Footage on its way does not go into the phone's backup at Apple or on a computer.
            var folder = folder, values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try FileManager.default.copyItem(at: file, to: self.file(job))
        } catch {
            try? FileManager.default.removeItem(at: home(job.id))
            throw .file("There is no room for \(name).")
        }
        do throws(InboxError) {
            if hashing { job.sha256 = try InboxFile.sha256(self.file(job)) }
            try save(job)
        } catch {
            remove(job.id)
            throw error
        }
        return job
    }

    public func save(_ job: InboxJob) throws(InboxError) {
        do { try JSONEncoder().encode(job).write(to: home(job.id).appendingPathComponent("job.json"), options: .atomic) } catch {
            throw .file("There is no room on this device.")
        }
    }

    public func load(_ id: String) -> InboxJob? {
        guard let data = try? Data(contentsOf: home(id).appendingPathComponent("job.json")) else { return nil }
        return try? JSONDecoder().decode(InboxJob.self, from: data)
    }

    public func jobs() -> [InboxJob] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap(load).sorted { ($0.added, $0.id) < ($1.added, $1.id) }
    }

    /// Pieces of files for uploads that are not on their way any more.
    func tidy(except flying: Set<InboxUploads.Try>) {
        let needed = Set(flying.map(part))
        for job in jobs() {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: home(job.id).path)) ?? [] where name.hasPrefix("part-") {
                let file = home(job.id).appendingPathComponent(name)
                if !needed.contains(file) { try? FileManager.default.removeItem(at: file) }
            }
        }
    }

    public func remove(_ id: String) { try? FileManager.default.removeItem(at: home(id)) }

    /// The server has it: the copy goes, the line stays.
    func emptied(_ job: InboxJob) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: home(job.id).path)) ?? [] where !["job.json", "thumbnail.jpg"].contains(name) {
            try? FileManager.default.removeItem(at: home(job.id).appendingPathComponent(name))
        }
    }
}
