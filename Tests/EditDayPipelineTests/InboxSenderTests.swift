import CryptoKit
@testable import EditDayInboxKit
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
            sender = InboxSender(queue: queue, uploads: uploads, pauses: [])
            await sender.start(client: client, configuration: .ephemeral)
        }

        deinit { uploads.invalidate(); try? FileManager.default.removeItem(at: root) }

        /// As after the app was killed: only the folder is left.
        func restart() async {
            uploads.invalidate()
            uploads = InboxUploads()
            sender = InboxSender(queue: queue, uploads: uploads, pauses: [])
            await sender.start(client: client, configuration: .ephemeral)
        }

        func add(_ bytes: Int, _ name: String) throws -> (InboxJob, String) {
            // Filled in one go: a loop over hundreds of megabytes takes most of the test in a debug build.
            var data = Data(count: bytes)
            data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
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
        let (video, hash) = try s.add(40 << 20, "IMG_1.MOV"), (photo, _) = try s.add(80, "b.heic")
        #expect(s.queue.jobs().map(\.state) == [.new, .new])
        await s.sender.send([video.id], to: s.project, wanted: false)
        let wanted = InboxProject(id: UUID().uuidString.lowercased(), title: "New one")
        await s.sender.send([photo.id], to: wanted, wanted: true)
        #expect(try await s.wait(video.id) { $0.state == .sent }?.problem == nil)
        #expect(try await s.wait(photo.id) { $0.state == .sent }?.done == 1)
        let waiting = try await s.mac.waiting().items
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
        #expect(try await s.mac.waiting().items.count == 1)
    }

    /// Two files on a full server started each other again without a pause: thousands of parts in seconds.
    @Test(.timeLimit(.minutes(2))) func filesTheServerRefusesDoNotTryOnForEver() async throws {
        let s = try await Setup()
        let ids = try [s.add(9 << 20, "a.mov").0.id, s.add(9 << 20, "b.mov").0.id]
        // Room to announce them, none to write them.
        let partial = s.server.folder.appendingPathComponent("partial").path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: partial)
        await s.sender.send(ids, to: s.project, wanted: false)
        for id in ids { #expect(try await s.wait(id) { $0.problem != nil }?.problem == InboxError.diskFull.message) }
        try await Task.sleep(for: .seconds(1))
        let before = await s.uploads.inFlight().count
        let sum = { s.server.tried() }
        let first = sum()
        try await Task.sleep(for: .seconds(1))
        #expect(before == 0 && sum() == first && first < 20, "\(first) then \(sum())")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: partial)
        await s.sender.advance()
        for id in ids { #expect(try await s.wait(id) { $0.state == .sent }?.state == .sent) }
    }

    /// The retry after a server was away used to bring back what the server had refused, again and again.
    @Test(.timeLimit(.minutes(2))) func aRetryDoesNotBringBackWhatWasRefused() async throws {
        let s = try await Setup()
        let partial = s.server.folder.appendingPathComponent("partial").path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: partial)
        let id = try s.add(9 << 20, "a.mov").0.id
        await s.sender.send([id], to: s.project, wanted: false)
        #expect(try await s.wait(id) { $0.problem != nil }?.problem == InboxError.diskFull.message)
        for _ in 0..<200 where await !s.uploads.inFlight().isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: partial)
        await s.sender.tryAgain()
        try await Task.sleep(for: .milliseconds(500))
        #expect(s.queue.load(id)?.state == .sending)
        // Somebody opens the app.
        await s.sender.advance()
        #expect(try await s.wait(id) { $0.state == .sent }?.state == .sent)
    }

    /// One part that the server could not take for a moment stopped the whole queue without a word.
    @Test(.timeLimit(.minutes(2))) func oneRefusedPartDoesNotStopTheQueue() async throws {
        let s = try await Setup()
        let sender = InboxSender(queue: s.queue, uploads: s.uploads, pauses: [0.2])
        await sender.start(client: s.client, configuration: .ephemeral)
        let ids = try [s.add(120 << 20, "a.mov").0.id, s.add(20 << 20, "b.mov").0.id]
        let partial = s.server.folder.appendingPathComponent("partial").path
        await sender.send(ids, to: s.project, wanted: false)
        for _ in 0..<500 where s.server.tried() < 2 { try await Task.sleep(for: .milliseconds(2)) }
        let before = s.server.tried(" part 507")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: partial)
        for _ in 0..<500 where s.server.tried(" part 507") == before { try await Task.sleep(for: .milliseconds(1)) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: partial)
        // Nobody opens the app. Every file either arrives or says why not.
        for id in ids {
            let job = try await s.wait(id) { $0.state == .sent || $0.problem == InboxError.diskFull.message }
            #expect(job?.state == .sent || job?.problem == InboxError.diskFull.message, "\(String(describing: job)) \(s.server.log.suffix(3000))")
        }
        await sender.advance()
        for id in ids { #expect(try await s.wait(id) { $0.state == .sent }?.state == .sent) }
    }

    /// The same clip for another project: nothing is sent, unless what the server has of it went bad.
    @Test(.timeLimit(.minutes(2)), arguments: [false, true]) func aClipTheServerHasAlreadyIsReadAgainThere(bad: Bool) async throws {
        let s = try await Setup()
        let (first, hash) = try s.add(9 << 20, "a.mov"), again = try s.queue.add(s.root.appendingPathComponent("a.mov"))
        await s.sender.send([first.id], to: s.project, wanted: false)
        #expect(try await s.wait(first.id) { $0.state == .sent }?.state == .sent)
        let stored = s.server.folder.appendingPathComponent("blobs/me/\(hash.prefix(2))/\(hash)")
        if bad {
            let file = try FileHandle(forWritingTo: stored)
            try file.write(contentsOf: Data("rotten".utf8))
            try file.close()
        }
        await s.sender.send([again.id], to: s.project, wanted: false)
        let sent = try await s.wait(again.id) { $0.state == .sent || $0.problem != nil }
        #expect(sent?.state == .sent && sent?.problem == nil, "\(String(describing: sent))")
        #expect(try InboxFile.sha256(stored) == hash)
        #expect(try await s.mac.waiting().items.count == 2)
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
        let (long, _) = try s.add(300 << 20, "long.mov"), (next, _) = try s.add(800, "next.jpg")
        await s.sender.send([long.id, next.id], to: s.project, wanted: false)
        await s.sender.cancel(long.id)
        #expect(try await s.wait(next.id) { $0.state == .sent }?.state == .sent)
        #expect(s.queue.jobs().map(\.id) == [next.id])
    }

    @Test(.timeLimit(.minutes(2))) func theServerComesBackAndNobodyTouchesThePhone() async throws {
        let s = try await Setup()
        let sender = InboxSender(queue: s.queue, uploads: s.uploads, pauses: [0.2])
        await sender.start(client: s.client, configuration: .ephemeral)
        let (job, _) = try s.add(20 << 20, "long.mov")
        s.server.kill()
        await sender.send([job.id], to: s.project, wanted: false)
        #expect(try await s.wait(job.id) { $0.problem != nil }?.problem == InboxError.unreachable.message)
        try s.server.start()
        #expect(try await s.wait(job.id) { $0.state == .sent }?.problem == nil)
        #expect(s.queue.load(job.id)?.state == .sent)
    }

    @Test(.timeLimit(.minutes(2))) func theMacHearsOfAllFilesBeforeTheFirstOneIsSent() async throws {
        let s = try await Setup()
        var ids: [String] = []
        for n in 1...3 { ids.append(try s.add(n == 1 ? 200 << 20 : 8000, "\(n).mov").0.id) }
        let sender = s.sender, project = s.project, sending = ids
        async let sent: Void = sender.send(sending, to: project, wanted: false)
        var most = 0
        for _ in 0..<400 where most < 3 {
            let waiting = try await s.mac.waiting()
            most = max(most, (waiting.coming.first?.files ?? 0) + waiting.items.count)
            // The long one was picked first; until it is there the others are the only ones ready.
            if most < 3 { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(most == 3)
        await sent
        for id in ids { #expect(try await s.wait(id) { $0.state == .sent }?.state == .sent) }
        #expect(try await s.mac.waiting().items.map(\.id) == ids, "in the order they were picked")
        // The phone hears that the Mac has one.
        try await s.mac.taken(ids[1])
        await sender.arrived(try await s.client.arrived())
        #expect(s.queue.jobs().map { $0.arrived == true } == [false, true, false])
        await sender.arrived([], now: Date(timeIntervalSinceNow: 8 * 86400))
        #expect(s.queue.jobs().map(\.id) == [ids[0], ids[2]])
    }

    @Test(.timeLimit(.minutes(2))) func stoppingAFileGivesItsRoomOnTheServerBack() async throws {
        let s = try await Setup()
        let (job, _) = try s.add(400 << 20, "long.mov")
        await s.sender.send([job.id], to: s.project, wanted: false)
        #expect(try await s.mac.waiting().coming.first?.files == 1)
        await s.sender.cancel(job.id)
        var left = 1
        for _ in 0..<200 where left > 0 {
            left = try await s.mac.waiting().coming.count
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(left == 0 && s.queue.jobs().isEmpty)
    }

    @Test func piecesLeftFromACrashGoButNotThoseOnTheirWay() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tidy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = InboxQueue(folder: root.appendingPathComponent("q")), file = root.appendingPathComponent("a.mov")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: file)
        let job = try queue.add(file, hashing: true)
        #expect(job.sha256 == InboxFile.hex(SHA256.hash(data: Data("abc".utf8))))
        let tries = (0..<3).map { InboxUploads.Try(.init(job: job.id, number: $0)) }
        for one in tries { try Data().write(to: queue.part(one)) }
        queue.tidy(except: [tries[1]])
        #expect(try FileManager.default.contentsOfDirectory(atPath: queue.file(job).deletingLastPathComponent().path).sorted()
            == ["job.json", "media", queue.part(tries[1]).lastPathComponent])
    }

    @Test func everyTryHasItsOwnFileAndSaysWhetherTheAppSlept() {
        let queue = InboxQueue(folder: URL(fileURLWithPath: "/q")), part = InboxUploads.Part(job: "a", number: 3)
        let first = InboxUploads.Try(part), again = InboxUploads.Try(part, late: true)
        // Else the end of a stopped try would take away the file that the next one is sending from.
        #expect(queue.part(first) != queue.part(again))
        #expect(!first.late && again.late)
        #expect(InboxUploads.Try(note: again.note) == again)
        #expect(InboxUploads.Try(note: "a/3") == nil && InboxUploads.Try(note: nil) == nil)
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
