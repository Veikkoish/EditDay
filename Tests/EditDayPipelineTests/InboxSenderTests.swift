import CryptoKit
import EditDayInboxKit
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

/// The phone's side against the real server, with an ordinary session in place of the background one.
@Suite(.serialized, .enabled(if: python != nil)) struct InboxSenderTests {
    private final class Setup {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sender-\(UUID().uuidString)")
        let server: InboxServer
        let queue: InboxQueue
        let client: InboxClient
        let mac: InboxClient
        var uploads = InboxUploads()
        var sender: InboxSender
        let project = InboxProject(id: "p1", title: "Coils")

        init() async throws {
            server = try InboxServer(root.appendingPathComponent("server"))
            queue = InboxQueue(folder: root.appendingPathComponent("queue"))
            client = try await server.phone()
            let url = try InboxAddress.parse(server.address)
            let token = try await InboxClient(address: url, token: nil).pair(code: String(server.admin("pair", "mac").prefix(11)), name: "Mac").token
            mac = InboxClient(address: url, token: token)
            try await mac.publish([project])
            sender = InboxSender(queue: queue, uploads: uploads)
            await sender.start(client: client, configuration: .ephemeral)
        }

        deinit { uploads.invalidate(); try? FileManager.default.removeItem(at: root) }

        /// As after the app was killed: only the folder is left.
        func restart() async {
            uploads.invalidate()
            uploads = InboxUploads()
            sender = InboxSender(queue: queue, uploads: uploads)
            await sender.start(client: client, configuration: .ephemeral)
        }

        func add(_ bytes: Int, _ name: String, seed: UInt64 = 1) throws -> (InboxJob, String) {
            var state = seed
            let data = Data((0..<bytes / 8).flatMap { _ in
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return withUnsafeBytes(of: state, Array.init)
            })
            let file = root.appendingPathComponent(name)
            try data.write(to: file)
            return (try queue.add(file), InboxFile.hex(SHA256.hash(data: data)))
        }

        func wait(_ id: String, until done: (InboxJob) -> Bool) async throws -> InboxJob? {
            for _ in 0..<1500 {
                if let job = queue.load(id), done(job) { return job }
                try await Task.sleep(for: .milliseconds(20))
            }
            return queue.load(id)
        }
    }

    @Test(.timeLimit(.minutes(2))) func aVideoAndAPhotoArriveWhole() async throws {
        let s = try await Setup()
        let (video, hash) = try s.add(40 << 20, "IMG_1.MOV"), (photo, _) = try s.add(80, "b.heic", seed: 5)
        #expect(s.queue.jobs().map(\.state) == [.new, .new])
        await s.sender.send([video.id], to: s.project, wanted: false)
        let wanted = InboxProject(id: UUID().uuidString.lowercased(), title: "New one")
        await s.sender.send([photo.id], to: wanted, wanted: true)
        #expect(try await s.wait(video.id) { $0.state == .sent }?.problem == nil)
        #expect(try await s.wait(photo.id) { $0.state == .sent }?.done == 1)
        let waiting = try await s.mac.waiting()
        #expect(waiting.count == 2 && waiting.first { $0.id == video.id }?.sha256 == hash)
        #expect(waiting.first { $0.id == photo.id }?.wantedTitle == "New one")
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.queue.folder.appendingPathComponent(video.id).path) == ["job.json"])
        await s.sender.cancel(video.id)
        #expect(s.queue.jobs().map(\.id) == [photo.id])
    }

    @Test(.timeLimit(.minutes(2))) func goesOnAfterTheServerAndTheAppWereAway() async throws {
        let s = try await Setup()
        let (job, _) = try s.add(48 << 20, "long.mov")
        s.server.kill()
        await s.sender.send([job.id], to: s.project, wanted: false)
        let stuck = try await s.wait(job.id) { $0.problem != nil }
        #expect(stuck?.state == .sending && stuck?.problem == InboxError.unreachable.message)
        try s.server.start()
        // One part is there already; the app is killed with others on their way.
        let sum = try #require(s.queue.load(job.id)?.sha256)
        let answer = try await s.client.announce(.init(name: job.name, kind: job.kind, size: job.size, sha256: sum, project: "p1"), id: job.id)
        try await s.client.send(part: 2, InboxFile.part(2, of: s.queue.file(job), size: job.size, partSize: answer.partSize), of: job.id)
        let old = s.sender
        let sending = Task { await old.advance() }
        try await Task.sleep(for: .milliseconds(60))
        await s.restart()
        await sending.value
        await s.sender.advance()
        let sent = try await s.wait(job.id) { $0.state == .sent }
        #expect(sent?.state == .sent && sent?.problem == nil, "\(String(describing: sent))")
        #expect(try await s.mac.waiting().count == 1)
    }

    @Test(.timeLimit(.minutes(2))) func aProjectThatIsGoneCanBeChosenAgain() async throws {
        let s = try await Setup()
        let (job, _) = try s.add(800, "a.jpg")
        await s.sender.send([job.id], to: InboxProject(id: "gone", title: "Gone"), wanted: false)
        #expect(s.queue.load(job.id)?.problem == InboxError.unknownProject.message)
        await s.sender.chooseAgain(job.id)
        let fresh = try #require(s.queue.jobs().first)
        #expect(s.queue.jobs().count == 1 && fresh.state == .new && fresh.id != job.id)
        await s.sender.send([fresh.id], to: s.project, wanted: false)
        #expect(try await s.wait(fresh.id) { $0.state == .sent }?.state == .sent)
    }

    @Test(.timeLimit(.minutes(2))) func stoppingOneLetsTheNextOneGo() async throws {
        let s = try await Setup()
        // More than all places for parts.
        let (long, _) = try s.add(300 << 20, "long.mov"), (next, _) = try s.add(800, "next.jpg", seed: 9)
        await s.sender.send([long.id, next.id], to: s.project, wanted: false)
        await s.sender.cancel(long.id)
        #expect(try await s.wait(next.id) { $0.state == .sent }?.state == .sent)
        #expect(s.queue.jobs().map(\.id) == [next.id])
    }

    @Test func eachWakeIsAnsweredOnlyWhenItsOwnWorkIsDone() {
        let uploads = InboxUploads(), done = Mutex(0)
        uploads.whenQuiet { done.withLock { $0 += 1 } }
        #expect(done.withLock { $0 } == 0)
        uploads.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
        #expect(done.withLock { $0 } == 1)
        uploads.whenQuiet { done.withLock { $0 += 1 } }
        #expect(done.withLock { $0 } == 1, "the second wake has not been worked on yet")
        uploads.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
        #expect(done.withLock { $0 } == 2)
    }

    @Test func theQueueTakesOnlyMediaAndNeverHalfACopy() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = InboxQueue(folder: root.appendingPathComponent("q"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["notes.txt", "empty.jpg"] {
            try Data((name == "empty.jpg" ? "" : "x").utf8).write(to: root.appendingPathComponent(name))
            #expect(throws: InboxError.self) { try queue.add(root.appendingPathComponent(name)) }
        }
        #expect(throws: InboxError.self) { try queue.add(root.appendingPathComponent("missing.jpg")) }
        try FileManager.default.createDirectory(at: queue.folder.appendingPathComponent("half"), withIntermediateDirectories: true)
        #expect(queue.jobs().isEmpty)
    }
}
