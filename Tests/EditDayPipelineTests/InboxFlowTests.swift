import CryptoKit
import EditDayCore
import EditDayInboxKit
import Foundation
import Testing
@testable import EditDayPipeline

/// The way Veikko uses it: pick videos on the phone, name a project, send; later open it on the Mac.
@Suite(.serialized, .enabled(if: python != nil && hasFFmpeg)) struct InboxFlowTests {
    private struct Setup {
        let f: SessionFixture
        let server: InboxServer
        let inbox: Inbox
        let phone: InboxClient
        let root: URL
        let wanted = InboxProject(id: UUID().uuidString.lowercased(), title: "Mug warmer")
        let video: Data

        init() async throws {
            f = try SessionFixture(video: true)
            root = f.dir.deletingLastPathComponent()
            server = try InboxServer(root.appendingPathComponent("server-data"))
            inbox = Inbox(paths: f.sb.paths, projectsDir: root)
            // As it is pasted: the whole line.
            try server.admin("address", server.address)
            let line = try #require(server.admin("pair", "mac").split(separator: "\n").last { $0.hasPrefix("EditDay mac") })
            try await inbox.connect(address: String(line), code: "")
            phone = try await server.phone()
            video = try Data(contentsOf: f.dir.appendingPathComponent("media/a.mp4"))
        }

        /// Another recording each time: bytes after the end of an MP4 do not matter.
        func clip(_ n: Int) -> Data { video + Data(count: 8 * n) }

        func announce(_ n: Int) async throws -> (String, InboxProgress) {
            let id = UUID().uuidString.lowercased(), data = clip(n)
            let file = InboxAnnouncement(name: "IMG_\(n).MOV", kind: .video, size: data.count, sha256: InboxFile.hex(SHA256.hash(data: data)),
                                         wanted: wanted.id, place: n)
            return (id, try await phone.announce(file, id: id))
        }

        func finish(_ n: Int, _ id: String, _ answer: InboxProgress) async throws {
            for part in answer.missing { try await phone.send(part: part, clip(n).dropFirst(part * answer.partSize).prefix(answer.partSize), of: id) }
            #expect(try await phone.finish(id).state == .ready)
        }

        func project() throws -> (Project, URL) {
            let listing = try #require(try inbox.projects().first { $0.title == "Mug warmer" })
            let folder = URL(fileURLWithPath: listing.path)
            return (try ProjectStore(directory: folder).load(), folder)
        }

        func names(_ project: Project) -> [String] {
            project.cuts.compactMap { cut in project.sources.first { $0.id == cut.source }?.path }.map { ($0 as NSString).lastPathComponent }
        }
    }

    @Test(.timeLimit(.minutes(2))) func theProjectIsThereAtOnceAndItsClipsComeInOrder() async throws {
        let s = try await Setup()
        try await s.phone.want(s.wanted)
        let (first, one) = try await s.announce(1), (second, two) = try await s.announce(2), (third, three) = try await s.announce(3)
        // Nothing is whole yet, but the project shows up and says what is coming.
        let made = try await s.inbox.fetch()
        #expect(made.made == ["Mug warmer"] && made.added.isEmpty && made.problems.isEmpty, "\(made)")
        #expect(try await s.phone.projects().projects.contains { $0.title == "Mug warmer" }, "the phone can choose it at once")
        let overview = try await s.inbox.overview()
        #expect(overview.coming.map(\.files) == [3] && overview.coming.first?.title == "Mug warmer")
        let (empty, folder) = try s.project()
        #expect(empty.sources.isEmpty)
        #expect(try Status().run(projectDir: folder, paths: s.f.sb.paths).warnings.contains { $0.contains("3 still being sent") })

        // The last one is through first.
        try await s.finish(3, third, three)
        #expect(try await s.inbox.fetch().added.map(\.name) == ["IMG_3.MOV"])
        try await s.finish(1, first, one)
        #expect(try await s.inbox.fetch().added.count == 1)
        #expect(s.names(try s.project().0) == ["IMG_1.MOV", "IMG_3.MOV"])
        #expect(try Status().run(projectDir: folder, paths: s.f.sb.paths).warnings.contains { $0.contains("1 still being sent") })
        try await s.finish(2, second, two)
        #expect(try await s.inbox.overview().entries.count == 1)
        #expect(try Status().run(projectDir: folder, paths: s.f.sb.paths).warnings.contains { $0.contains("1 not fetched") })
        #expect(try await s.inbox.fetch().added.count == 1)
        let (project, _) = try s.project()
        #expect(s.names(project) == ["IMG_1.MOV", "IMG_2.MOV", "IMG_3.MOV"])
        #expect(project.cuts.allSatisfy { $0.in == 0 && $0.outputStart == nil })
        #expect(try !Status().run(projectDir: folder, paths: s.f.sb.paths).warnings.contains { $0.contains("phone") })
        #expect(try await s.phone.arrived() == [first, second, third])
    }

    @Test(.timeLimit(.minutes(2))) func afterTheFirstEditNewClipsLeaveTheTimelineAlone() async throws {
        let s = try await Setup()
        try await s.phone.want(s.wanted)
        let (first, one) = try await s.announce(1), (second, two) = try await s.announce(2)
        try await s.finish(2, second, two)
        _ = try await s.inbox.fetch()
        let (_, folder) = try s.project()
        // Open in the app while the next one comes.
        let session = try await ProjectSession.open(folder, watch: false)
        _ = try ProjectStore(directory: folder).mutate(command: "test") { $0.cuts[0].out /= 2; return "trimmed" }
        try await s.finish(1, first, one)
        #expect(try await s.inbox.fetch().added.count == 1)
        let (project, _) = try s.project()
        #expect(project.sources.count == 2 && s.names(project) == ["IMG_2.MOV"])
        _ = await session.reload()
        #expect(await session.snapshot.project.sources.count == 2)
    }

    @Test(.timeLimit(.minutes(2))) func aCrashWhileMakingTheProjectLeavesOne() async throws {
        let s = try await Setup()
        try await s.phone.want(s.wanted)
        // Made, but the power went before it was noted.
        var state = InboxState()
        state.making = [s.wanted.id: "Mug warmer"]
        try state.save(s.inbox.folder)
        let left = try NewProject(paths: s.f.sb.paths).run(name: "Mug warmer", projectsDir: s.root)
        #expect(try await s.inbox.fetch().made == ["Mug warmer"])
        #expect(try s.inbox.projects().filter { $0.title.hasPrefix("Mug warmer") }.map(\.projectId) == [left.id])
        #expect(try await s.inbox.fetch() == InboxFetched())
        #expect(try await s.phone.projects().wanted.isEmpty)
    }

    @Test(.timeLimit(.minutes(2))) func whatDidNotWorkIsNotDownloadedAgainByItself() async throws {
        let s = try await Setup()
        try await s.phone.want(s.wanted)
        let data = Data("not a video".utf8), id = UUID().uuidString.lowercased()
        let answer = try await s.phone.announce(.init(name: "a.mov", kind: .video, size: data.count, sha256: InboxFile.hex(SHA256.hash(data: data)), wanted: s.wanted.id), id: id)
        for part in answer.missing { try await s.phone.send(part: part, data, of: id) }
        _ = try await s.phone.finish(id)
        #expect(try await s.inbox.fetch(again: false).problems.count == 1)
        #expect(try await s.inbox.fetch(again: false) == InboxFetched())
        #expect(try await s.inbox.fetch().problems.count == 1)
    }

    /// What the Mac shows and asks about before it connects, in the app and in the terminal.
    @Test func whereALineLeadsIsKnownBeforeConnecting() {
        let line = "EditDay mac https://box.tail1234.ts.net ABCDE-FGHJK"
        #expect(Inbox.host(in: line) == "box.tail1234.ts.net" && Inbox.hasCode(line))
        for bare in ["https://evil.example", " evil.example\n"] { #expect(Inbox.host(in: bare) == "evil.example" && !Inbox.hasCode(bare)) }
        for bad in ["", "http://evil.example", "https://me@evil.example", "EditDay mac nonsense", "https://evil.example/path"] {
            #expect(Inbox.host(in: bad) == nil && !Inbox.hasCode(bad), "\(bad)")
        }
    }

    @Test(.timeLimit(.minutes(2))) func devicesAreListedShutOutAndSignedOut() async throws {
        let s = try await Setup()
        let devices = try await s.inbox.devices()
        #expect(devices.map(\.role) == ["mac", "phone"] && devices.first?.you == true)
        try await s.inbox.revoke(try #require(devices.last).id)
        await #expect(throws: InboxError.notPaired) { try await s.phone.projects() }
        await #expect(throws: PipelineError.self) { try await s.inbox.revoke("../../v1/leave") }
        #expect(try await s.inbox.status().backup == nil)
        #expect(try await s.inbox.disconnect())
        #expect(!s.inbox.isConnected)
        #expect(try s.server.admin("devices").components(separatedBy: "REVOKED").count == 3)
        // With the server off, this Mac still forgets it, and says that the server does not know.
        try await s.inbox.connect(address: s.server.address, code: String(s.server.admin("pair", "mac").prefix(11)))
        s.server.kill()
        #expect(try await !s.inbox.disconnect())
        #expect(!s.inbox.isConnected)
        await #expect(throws: PipelineError.self) { try await s.inbox.connect(address: "EditDay phone https://box.example ABCDE-FGHJK", code: "") }
    }
}
