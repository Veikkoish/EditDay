import CryptoKit
import Foundation
import Testing
@testable import EditDayInboxKit

@Suite struct InboxKitTests {
    @Test func onlyAddressesThatKeepTheTokenPrivate() throws {
        #expect(try InboxAddress.parse(" Box.tail1234.ts.net/ ").absoluteString == "https://box.tail1234.ts.net")
        #expect(try InboxAddress.parse("https://box.example:8443").port == 8443)
        #expect(try InboxAddress.parse("http://127.0.0.1:8790").absoluteString == "http://127.0.0.1:8790")
        for bad in ["http://box.example", "http://192.168.1.4:8790", "http://100.64.1.2", "ftp://box", "https://me:pw@box", "https://box/path", "https://box?x=1",
                    "", "http://127.0.0.1.evil.example", "file:///etc/passwd", "https://"] {
            #expect(throws: InboxError.badAddress, "\(bad)") { try InboxAddress.parse(bad) }
        }
        #expect(throws: InboxError.badAddress) {
            try InboxClient(address: #require(URL(string: "http://box.example")), token: "t").request("GET", "v1/items")
        }
    }

    @Test func onlyWhatTheServerShowsConnectsADevice() throws {
        let good = try #require(InboxInvitation("EditDay phone https://box.tail1234.ts.net ABCDE-FGH23\n"))
        #expect(good.role == "phone" && good.address.absoluteString == "https://box.tail1234.ts.net" && good.code == "ABCDE-FGH23")
        #expect(InboxInvitation("EditDay mac http://127.0.0.1:8790 ABCDE-FGHJK")?.role == "mac")
        for bad in ["", "https://box.ts.net", "EditDay phone http://box.example ABCDE-FGHJK", "EditDay admin https://box ABCDE-FGHJK", "EditDay phone https://box abc",
                    "EditDay phone https://box ABCDE-FGHJK more", "editday://pair?address=https://box&code=ABCDE-FGHJK"] {
            #expect(InboxInvitation(bad) == nil, "\(bad)")
        }
    }

    @Test func aBusyServerOrProxyIsTriedAgain() {
        #expect(InboxError.from(status: 409, body: Data(#"{"error":"parts-missing"}"#.utf8)) == .wrongBytes, "sent again")
        for status in [502, 503, 504] { #expect(InboxError.from(status: status, body: Data("<html>".utf8)).isPassing) }
        #expect(!InboxError.from(status: 507, body: Data(#"{"error":"disk-full"}"#.utf8)).isPassing && !InboxError.notPaired.isPassing)
    }

    /// Security review of 2026-12-24: a server that was taken over crashed the Mac with numbers and wrote into the terminal with names.
    @Test func whatAServerSaysIsLookedAtFirst() throws {
        let id = UUID().uuidString.lowercased(), hash = String(repeating: "a", count: 64), evil = "a\u{1B}]0;x\u{7}\u{9B}2J\u{202E}b\n"
        func coming(_ files: Int, _ size: Int) -> InboxWaiting.Coming { .init(files: files, size: size) }
        let item = InboxItem(id: id, name: evil, kind: .video, size: 1, sha256: hash, wanted: id, wantedTitle: evil)
        let waiting = InboxWaiting(items: [item], coming: [coming(.max, 1), coming(1, .max), coming(0, 0), coming(1, -1), coming(2, 5)]
            + Array(repeating: coming(100_000, 0), count: 20_000)).sound
        #expect(waiting.coming.first == coming(2, 5) && waiting.coming.reduce(0) { $0 + $1.files } < 1_000_000_000)
        #expect(waiting.items[0].name == "a]0;x2Jb" && waiting.items[0].wantedTitle == "a]0;x2Jb")
        for backup in [-1e300, 1e300, .infinity, .nan] { #expect(InboxStatus(free: -5, backup: backup).sound == InboxStatus(free: 0)) }
        #expect(InboxStatus(free: 5, backup: 1_798_000_000).sound.backup == 1_798_000_000)
        let device = InboxDevice(id: "0123456789abcdef", name: evil, role: "phone", added: 1e300, seen: -1e300)
        #expect(device.sound == InboxDevice(id: device.id, name: "a]0;x2Jb", role: "phone", added: 0))
        #expect(InboxDevice(id: evil, name: "x", role: "phone", added: 0).sound == nil && InboxDevice(id: device.id, name: "x", role: evil, added: 0).sound == nil)
        let projects = InboxProjects(projects: [.init(id: "p", title: evil)], wanted: [.init(id: "../x", title: "x"), .init(id: id, title: evil)]).sound
        #expect(projects.projects[0].title == "a]0;x2Jb" && projects.wanted.map(\.id) == [id])
        #expect(InboxSound.text("👩‍💻 Mökki 2") == "👩‍💻 Mökki 2")
    }

    @Test func queuedFootageStaysOutOfBackups() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clip = folder.appendingPathComponent("a.mov")
        try Data("x".utf8).write(to: clip)
        let queue = InboxQueue(folder: folder.appendingPathComponent("queue"))
        try queue.add(clip)
        #expect(try queue.folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func namesFromElsewhereStayNames() {
        #expect(InboxFile.safeName("Käsi 🎬.MOV") == "Käsi 🎬.MOV")
        #expect(InboxFile.safeName("../../.zshrc") == "zshrc")
        #expect(InboxFile.safeName("a/b\\c:d.jpg") == "d.jpg")
        #expect(InboxFile.safeName("..") == "file" && InboxFile.safeName("") == "file" && InboxFile.safeName("/") == "file")
        #expect(InboxFile.safeName("a\n\u{0}b.mp4") == "ab.mp4")
        #expect(InboxFile.safeName(String(repeating: "ä", count: 300) + ".jpg").utf8.count < 200)
        #expect(InboxFile.kind(ofName: "x.HEIC") == .photo && InboxFile.kind(ofName: "x.mov") == .video && InboxFile.kind(ofName: "x.m4a") == .audio)
        // A text file would replace the project's script.
        for name in ["x.md", "x.txt", "x", "x.svg", "x.app", "x.json"] { #expect(InboxFile.kind(ofName: name) == nil, "\(name)") }
    }

    @Test func partsAreTheWholeFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("parts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        for size in [1, 999, 1000, 1001, 3500] {
            let data = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            try data.write(to: file)
            let count = InboxFile.partCount(size: size, partSize: 1000)
            #expect(count == (size + 999) / 1000)
            let joined = try (0..<count).reduce(Data()) { try $0 + InboxFile.part($1, of: file, size: size, partSize: 1000) }
            #expect(joined == data)
            #expect(try InboxFile.sha256(file) == InboxFile.hex(SHA256.hash(data: data)))
        }
        // Shorter than when it was announced.
        #expect(throws: InboxError.self) { try InboxFile.part(3, of: file, size: 4000, partSize: 1000) }
        #expect(throws: InboxError.cancelled) { try InboxFile.sha256(file, cancelled: { true }) }
    }

    /// The Python tests check the same examples against the server.
    @Test func bothSidesSpeakTheSame() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("server/tests/messages.json")
        let all = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        func example(_ name: String) throws -> Data { try JSONSerialization.data(withJSONObject: #require(all[name])) }
        #expect(try JSONDecoder().decode(InboxPairing.self, from: example("pair")).role == "mac")
        #expect(try JSONDecoder().decode(InboxProjects.self, from: example("projects")).wanted.first?.title == "Mug warmer")
        #expect(try JSONDecoder().decode(InboxProgress.self, from: example("progress")).missing == [0, 2])
        let announced = try JSONDecoder().decode(InboxAnnouncement.self, from: example("announce"))
        let sent = try JSONSerialization.jsonObject(with: JSONEncoder().encode(announced)) as? NSDictionary
        #expect(sent == (all["announce"] as? NSDictionary))
        let waiting = try JSONDecoder().decode(InboxWaiting.self, from: example("items"))
        #expect(waiting.coming.first?.files == 2)
        struct Devices: Decodable { var devices: [InboxDevice] }
        #expect(try JSONDecoder().decode(Devices.self, from: example("devices")).devices.first?.seen == nil)
        #expect(try JSONDecoder().decode(InboxStatus.self, from: example("status")).free == 1_000_000)
        var item = try #require(waiting.items.first)
        #expect(item.place == 3)
        #expect(item.isSound && item.project == nil)
        item.size = .max
        #expect(!item.isSound)
        item.size = 5
        item.id = "../../x"
        #expect(!item.isSound)
        #expect(InboxError.from(status: 507, body: try example("error")) == .diskFull)
        #expect(InboxError.from(status: 500, body: Data("<html>".utf8)) == .refused(status: 500, word: ""))
        #expect(InboxError.from(status: 400, body: Data(#"{"error":"a b://c?d"}"#.utf8)) == .refused(status: 400, word: "abcd"))
    }
}
