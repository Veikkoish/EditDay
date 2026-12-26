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
        struct Items: Decodable { var items: [InboxItem] }
        var item = try #require(try JSONDecoder().decode(Items.self, from: example("items")).items.first)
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
