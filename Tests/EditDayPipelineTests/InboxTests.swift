import CryptoKit
import EditDayCore
import EditDayInboxKit
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

let python = ["/usr/bin/python3", "/opt/homebrew/bin/python3"].first { FileManager.default.isExecutableFile(atPath: $0) }

/// The real server from `server/`, on this machine only, with its own folder.
final class InboxServer {
    let folder: URL
    private(set) var process = Process()
    private(set) var port = 0
    private var lives: [Pipe] = []

    init(_ folder: URL) throws {
        self.folder = folder
        try start(port: 0)
    }

    deinit { kill() }

    private func make(_ arguments: [String]) throws -> (Process, Pipe) {
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: try #require(python))
        process.arguments = ["-B", "-m", "editday_inbox", "--data", folder.path] + arguments
        process.currentDirectoryURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("server")
        process.standardOutput = out
        // Nothing is ever written; it ends when this process does, also by a crash, and the server with it.
        let life = Pipe()
        process.standardInput = life
        lives.append(life)
        let log = folder.appendingPathExtension("log")
        if arguments.first == "serve" {
            try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: nil) }
            let end = try FileHandle(forWritingTo: log)
            try end.seekToEnd()
            process.standardError = end
        } else { process.standardError = FileHandle.nullDevice }
        try process.run()
        return (process, out)
    }

    /// How many parts came, good or not.
    func tried(_ what: String = " part ") -> Int { log.components(separatedBy: what).count - 1 }
    var log: String { (try? String(contentsOf: folder.appendingPathExtension("log"), encoding: .utf8)) ?? "" }

    func start(port wanted: Int? = nil) throws {
        let (process, out) = try make(["serve", "--until-input-ends", "--port", "\(wanted ?? port)"])
        self.process = process
        let line = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
        port = try #require(line.firstMatch(of: /:(\d+)/).flatMap { Int($0.1) }, "\(line)")
    }

    func kill() { if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL); Self.wait(process) } }

    /// `waitUntilExit` can miss the end on a thread that Swift reuses.
    private static func wait(_ process: Process) { while process.isRunning { usleep(5000) } }

    @discardableResult func admin(_ arguments: String...) throws -> String {
        let (process, out) = try make(arguments)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        Self.wait(process)
        return text
    }

    var address: String { "http://127.0.0.1:\(port)" }

    func phone() async throws -> InboxClient {
        let url = try InboxAddress.parse(address)
        let code = try String(admin("pair", "phone").prefix(11))
        return InboxClient(address: url, token: try await InboxClient(address: url, token: nil).pair(code: code, name: "Phone").token)
    }
}

@Suite(.serialized, .enabled(if: python != nil)) struct InboxTests {
    private struct Setup {
        let f: SessionFixture
        let server: InboxServer
        let inbox: Inbox
        let phone: InboxClient
        let root: URL
    }

    private func setup() async throws -> Setup {
        let f = try SessionFixture(video: hasFFmpeg)
        let root = f.dir.deletingLastPathComponent()
        let server = try InboxServer(root.appendingPathComponent("server-data"))
        let inbox = Inbox(paths: f.sb.paths, projectsDir: root)
        try ActiveProject(path: f.dir.path).save(paths: f.sb.paths)
        try await inbox.connect(address: server.address, code: String(server.admin("pair", "mac").prefix(11)))
        return Setup(f: f, server: server, inbox: inbox, phone: try await server.phone(), root: root)
    }

    @discardableResult
    private func send(_ data: Data, _ name: String, _ kind: InboxKind, project: String? = nil, wanted: String? = nil, from phone: InboxClient) async throws -> String {
        let id = UUID().uuidString.lowercased()
        let file = InboxAnnouncement(name: name, kind: kind, size: data.count, sha256: InboxFile.hex(SHA256.hash(data: data)), project: project, wanted: wanted)
        let answer = try await phone.announce(file, id: id)
        for n in answer.missing { try await phone.send(part: n, data.dropFirst(n * answer.partSize).prefix(answer.partSize), of: id) }
        #expect(try await phone.finish(id).state == .ready)
        return id
    }

    @Test(.timeLimit(.minutes(2))) func fromThePhoneIntoAProject() async throws {
        let s = try await setup(), project = try s.f.store.load().id
        #expect(try await s.phone.projects().projects.map(\.id) == [project])
        let photo = Data((0..<9_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7 >> 3) })
        let id = try await send(photo, "Käsi.JPG", .photo, project: project, from: s.phone)
        #expect(try await s.inbox.waiting().map(\.place) == [.project(title: try s.f.store.load().title)])
        let fetched = try await s.inbox.fetch()
        #expect(fetched.added.map(\.name) == ["Käsi.JPG"] && fetched.problems.isEmpty, "\(fetched)")
        let file = s.f.dir.appendingPathComponent("assets/inbox/Käsi.JPG")
        #expect(try Data(contentsOf: file) == photo)
        #expect(try await s.inbox.waiting().isEmpty)
        #expect(try await s.inbox.fetch() == InboxFetched())
        #expect(!FileManager.default.fileExists(atPath: s.inbox.folder.appendingPathComponent(id).path), "nothing is left behind")
        #expect(try s.server.admin("items").contains("taken"), "the server keeps it")
        let secret = s.f.sb.paths.secretsDir.appendingPathComponent("inbox.json")
        #expect(try FileManager.default.attributesOfItem(atPath: secret.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test(.enabled(if: hasFFmpeg), .timeLimit(.minutes(2))) func aNewProjectIsMadeOnceAndDoesNotTakeOver() async throws {
        let s = try await setup(), wanted = UUID().uuidString.lowercased()
        let video = try Data(contentsOf: #require(try s.f.store.load().sources.first.map { s.f.dir.appendingPathComponent($0.path) }))
        try await s.phone.want(InboxProject(id: wanted, title: "Mug / warmer"))
        try await send(video, "IMG_1.MOV", .video, wanted: wanted, from: s.phone)
        #expect(try await s.inbox.waiting().map(\.place) == [.new(title: "Mug / warmer")])
        #expect(try await s.inbox.fetch(only: []) == InboxFetched())
        let first = try await s.inbox.fetch()
        let made = try #require(first.added.first, "\(first)")
        try await send(video + Data(count: 8), "IMG_2.MOV", .video, wanted: wanted, from: s.phone)
        let second = try await s.inbox.fetch()
        #expect(second.added.first?.projectDir == made.projectDir, "\(second)")
        let project = try ProjectStore(directory: URL(fileURLWithPath: made.projectDir)).load()
        #expect(project.sources.count == 2 && project.cuts.map(\.source) == ["a", "b"] && project.timelineCleared == nil)
        #expect(try ActiveProject.load(paths: s.f.sb.paths)?.path == s.f.dir.path)
        #expect(try await s.phone.projects().wanted.isEmpty)
    }

    @Test(.timeLimit(.minutes(2))) func goesOnAfterABreakAndNeverAddsTwice() async throws {
        let s = try await setup(), project = try s.f.store.load().id
        let photo = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 13 >> 2) })
        let id = try await send(photo, "a.png", .photo, project: project, from: s.phone)
        // Half of it came before the break.
        let partial = s.inbox.folder.appendingPathComponent("\(id)/a.png.part")
        try FileManager.default.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try photo.prefix(1_234_567).write(to: partial)
        let from = Mutex<Double?>(nil)
        s.server.kill()
        await #expect(throws: PipelineError.user(InboxError.unreachable.message)) { try await s.inbox.fetch() }
        try s.server.start()
        let fetched = try await s.inbox.fetch { _, done in from.withLock { $0 = $0 ?? done } }
        #expect(fetched.added.count == 1 && (from.withLock { $0 } ?? 0) > 0.4, "\(fetched)")
        // Added, but the power went before the server or this Mac noted it.
        let again = try await send(photo, "a.png", .photo, project: project, from: s.phone)
        #expect(try await s.inbox.fetch(only: [again]).added.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.f.dir.appendingPathComponent("assets/inbox").path).filter { $0.hasSuffix("png") } == ["a.png"])
    }

    @Test(.timeLimit(.minutes(2))) func badMediaAndMissingProjectsWaitAndSaySo() async throws {
        let s = try await setup(), project = try s.f.store.load().id
        // Wrong bytes on this Mac from an earlier try: started again, not used.
        let photo = Data(repeating: 5, count: 5000)
        let id = try await send(photo, "b.jpg", .photo, project: project, from: s.phone)
        let partial = s.inbox.folder.appendingPathComponent("\(id)/b.jpg.part")
        try FileManager.default.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 9, count: 5000).write(to: partial)
        #expect(try await s.inbox.fetch().problems == ["b.jpg: " + InboxError.wrongBytes.message])
        #expect(try await s.inbox.waiting().first?.problem == InboxError.wrongBytes.message)
        // A script in disguise is refused, and does not stop the next one.
        try await send(Data("new script".utf8), "script.md", .photo, project: project, from: s.phone)
        let fetched = try await s.inbox.fetch()
        #expect(fetched.added.map(\.name) == ["b.jpg"] && fetched.problems.count == 1, "\(fetched)")
        #expect(!FileManager.default.fileExists(atPath: s.f.dir.appendingPathComponent("script.md").path))
        // The project is gone from the Mac.
        let lost = try await send(Data(repeating: 6, count: 10), "c.jpg", .photo, project: project, from: s.phone)
        let other = try NewProject(paths: s.f.sb.paths).run(name: "Other", projectsDir: s.root)
        let hidden = s.root.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: s.f.dir, to: hidden.appendingPathComponent("p"))
        #expect(try await s.inbox.waiting().first { $0.id == lost }?.place == .gone)
        #expect(try await s.inbox.fetch(only: [lost]).problems.count == 1)
        #expect(try await s.inbox.fetch(only: [lost], into: URL(fileURLWithPath: other.path)).added.count == 1)
        try FileManager.default.moveItem(at: hidden.appendingPathComponent("p"), to: s.f.dir)
        // Shut out on the server.
        let devices = try s.server.admin("devices")
        let mac = try #require(devices.split(separator: "\n").first { $0.contains(" mac ") }?.split(separator: " ").first)
        try s.server.admin("revoke", String(mac))
        await #expect(throws: PipelineError.user(InboxError.notPaired.message)) { try await s.inbox.waiting() }
        #expect(try await s.inbox.disconnect())
        #expect(!s.inbox.isConnected)
    }

    @Test func withoutAServerNothingHappens() async throws {
        let f = try SessionFixture(), inbox = Inbox(paths: f.sb.paths)
        #expect(!inbox.isConnected)
        await #expect(throws: PipelineError.self) { try await inbox.waiting() }
        await #expect(throws: PipelineError.user(InboxError.badAddress.message)) { try await inbox.connect(address: "http://box.example", code: "x") }
        await #expect(throws: PipelineError.user(InboxError.unreachable.message)) { try await inbox.connect(address: "http://127.0.0.1:1", code: "x") }
        #expect(!FileManager.default.fileExists(atPath: f.sb.paths.home.appendingPathComponent("inbox").path))
    }
}
