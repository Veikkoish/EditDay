import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import EditDayGraphics

struct BlenderTests {
    static func png(_ url: URL, width: Int, height: Int, rgba: [CGFloat]) throws {
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: PixelFrames.sRGB,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: rgba[0], green: rgba[1], blue: rgba[2], alpha: rgba[3]))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(out, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(out))
    }

    @Test func readsProgressAndTheReasonItStopped() {
        let seen = Seen()
        let output = BlenderOutput { frame, _ in seen.add(frame) }
        output.read(Data("Fra:1 Mem\nEDITDAY frame 0 0.41\nEDITDAY fra".utf8))
        output.read(Data("me 3 0.38\n".utf8))
        #expect(seen.frames == [0, 3] && output.reason == nil)
        output.read(Data("ZeroDivisionError: division by zero\n\nError: script failed, file: 'x', exiting.\n".utf8))
        #expect(output.reason == "ZeroDivisionError: division by zero")
        output.read(Data("EDITDAY error no scene named 'x'\nBlender quit\n".utf8))
        #expect(output.reason == "no scene named 'x'")
    }

    @Test func scriptsShipWithTheModule() throws {
        let folder = try #require(BlenderScripts.folder)
        for script in BlenderScript.allCases {
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(script.rawValue + ".py").path))
        }
        #expect(BlenderScripts.digest.count == 16)
    }

    @Test func aFrameCutOffWhileItWasWrittenIsNotComplete() throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("f_0000.png")
        try Self.png(file, width: 64, height: 64, rgba: [1, 0, 0, 1])
        #expect(BlenderEncoder.isComplete(file))
        let data = try Data(contentsOf: file)
        try data.prefix(data.count - 15).write(to: file)
        #expect(!BlenderEncoder.isComplete(file) && !BlenderEncoder.isComplete(dir.appendingPathComponent("none.png")))
    }

    /// Seven frames rendered every third: 0, 3 and 6, each held until the next, at full length.
    @Test(arguments: [false, true]) func draftFramesAreHeldForTheFullLength(transparent: Bool) async throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for (frame, red) in [(10, 0.2), (13, 0.5), (16, 0.9)] {
            try Self.png(BlenderEncoder.file(frame, in: dir, offset: 0), width: 320, height: 240, rgba: [red, 0, 0, transparent ? 0.5 : 1])
        }
        let clip = dir.appendingPathComponent("clip.mov")
        try await BlenderEncoder.encode(.init(frames: dir, offset: 10, range: 0..<7, step: 3, width: 320, height: 240, fps: 30, transparent: transparent), to: clip)
        let asset = AVURLAsset(url: clip)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(abs(try await asset.load(.duration).seconds - 7.0 / 30) < 0.001)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let alpha = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ContainsAlphaChannel) as? Bool ?? false
        #expect(alpha == transparent)
        let source = try await AlphaClipReader.Source.load(clip)
        // Reading waits for the system: on a thread of its own, never on one of Swift's.
        let reds: [Int] = try await withCheckedThrowingContinuation { done in
            Thread.detachNewThread {
                done.resume(with: Result {
                    var reds: [Int] = []
                    try AlphaClipReader.decode(source) { _, buffer in reds.append(PixelFrames.withView(buffer) { $0.rgba(160, 120).r } ?? -1) }
                    return reds
                })
            }
        }
        // Premultiplied: half-transparent red is stored at half its brightness.
        let share = transparent ? 0.5 : 1
        let expected = [51, 51, 51, 128, 128, 128, 230].map { Int(Double($0) * share) }
        #expect(reds.count == 7 && zip(reds, expected).allSatisfy { abs($0 - $1) <= 6 }, "\(reds)")
    }

    @Test func aMissingFrameStopsTheEncodeAndLeavesNothing() async throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.png(BlenderEncoder.file(0, in: dir, offset: 0), width: 320, height: 240, rgba: [1, 1, 1, 1])
        let clip = dir.appendingPathComponent("clip.mov")
        await #expect(throws: BlenderError.self) {
            try await BlenderEncoder.encode(.init(frames: dir, offset: 0, range: 0..<2, step: 1, width: 320, height: 240, fps: 30, transparent: false), to: clip)
        }
        #expect(!FileManager.default.fileExists(atPath: clip.path))
    }

    static func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("editday-blender-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Int] = []
        var frames: [Int] { lock.withLock { list } }
        func add(_ frame: Int) { lock.withLock { list.append(frame) } }
    }
}
