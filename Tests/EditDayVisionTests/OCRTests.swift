import EditDayCore
import Foundation
import Testing
@testable import EditDayVision

private func frames(_ texts: [String], dt: Double = 0.1) -> [OCRFrame] {
    texts.enumerated().map { OCRFrame(time: Double($0.offset) * dt, text: $0.element) }
}

@Test func collapseMergesIdenticalAndSplitsOnEmpty() {
    let cards = CardCollapse.collapse(frames: frames(["", "Hello", "hello.", "Hello", "", "", "World", "World"]), dt: 0.1)
    #expect(cards.count == 2)
    #expect(cards[0].text == "Hello")
    #expect(abs(cards[0].start - 0.1) < 1e-9 && abs(cards[0].end - 0.4) < 1e-9)
    #expect(cards[1].text == "World")
    #expect(abs(cards[1].start - 0.6) < 1e-9 && abs(cards[1].end - 0.8) < 1e-9)
}

@Test func collapseToleratesSingleFrameGlitch() {
    let glitch = CardCollapse.collapse(frames: frames(["the", "the", "tbe", "the", "the"]), dt: 0.1)
    #expect(glitch.count == 1)
    #expect(glitch[0].text == "the")
    // Two differing frames are real changes.
    let real = CardCollapse.collapse(frames: frames(["a", "b", "b", "a"]), dt: 0.1)
    #expect(real.count == 3)
    // Adjacent different texts without a gap split into consecutive cards.
    let adj = CardCollapse.collapse(frames: frames(["one", "one", "two", "two"]), dt: 0.1)
    #expect(adj.count == 2 && adj[0].end == adj[1].start)
}

@Test func collapseBridgesSingleEmptyFrame() {
    let one = CardCollapse.collapse(frames: frames(["the", "the", "", "the", "the"]), dt: 0.1)
    #expect(one.count == 1 && one[0].text == "the")
    #expect(abs(one[0].end - 0.5) < 1e-9)
    // Two empty frames are a real gap.
    #expect(CardCollapse.collapse(frames: frames(["the", "", "", "the"]), dt: 0.1).count == 2)
    // An empty frame between different texts does not merge them.
    #expect(CardCollapse.collapse(frames: frames(["a", "", "b"]), dt: 0.1).count == 2)
}

@Test func collapseEmptyInput() {
    #expect(CardCollapse.collapse(frames: [], dt: 0.1).isEmpty)
    #expect(CardCollapse.collapse(frames: frames(["", ""]), dt: 0.1).isEmpty)
}

private func ffmpegPath() -> String? {
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    let dirs = path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
    return dirs.map { ($0 as NSString).appendingPathComponent("ffmpeg") }
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}

@Test func ocrOnSyntheticVideo() async throws {
    guard let ffmpeg = ffmpegPath() else { return }
    let fontPath = ["/System/Library/Fonts/Supplemental/Arial.ttf", "/System/Library/Fonts/Helvetica.ttc"]
        .first { FileManager.default.fileExists(atPath: $0) }
    guard let font = fontPath else { return }
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("ocr-\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: out) }
    func dt(_ t: String, _ a: Double, _ b: Double) -> String {
        "drawtext=fontfile=\(font):text='\(t)':fontsize=48:fontcolor=white:x=(w-text_w)/2:y=h*0.7:enable='between(t,\(a),\(b))'"
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: ffmpeg)
    p.arguments = ["-y", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=black:s=270x480:r=30:d=3",
                   "-vf", "\(dt("hello", 0, 1)),\(dt("world", 1.5, 3))", "-pix_fmt", "yuv420p", out.path]
    try p.run(); p.waitUntilExit()
    #expect(p.terminationStatus == 0)
    let cards = try await ReferenceCaptionOCR().extract(video: out, fps: 10)
    #expect(cards.count == 2)
    guard cards.count == 2 else { return }
    #expect(cards[0].text.lowercased() == "hello")
    #expect(cards[1].text.lowercased() == "world")
    #expect(abs(cards[0].start - 0) < 0.25 && abs(cards[0].end - 1.0) < 0.25)
    #expect(abs(cards[1].start - 1.5) < 0.25 && abs(cards[1].end - 3.0) < 0.25)
}

/// Opt-in generator for refs/sim/captions.ref.json: `EDITDAY_WRITE_REF=<edit.mov> EDITDAY_BAND=0.55,0.85 swift test --filter writeReference`.
@Test func writeReference() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let src = env["EDITDAY_WRITE_REF"], let dst = env["EDITDAY_REF_OUT"] else { return }
    let b = (env["EDITDAY_BAND"] ?? "0.55,0.85").split(separator: ",").compactMap { Double($0) }
    let cards = try await ReferenceCaptionOCR().extract(video: URL(fileURLWithPath: src), band: b[0]...b[1])
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    try enc.encode(cards).write(to: URL(fileURLWithPath: dst))
}
