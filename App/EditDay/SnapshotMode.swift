import AppKit
import SwiftUI

/// Headless snapshot: `EditDay --snapshot <view> <out.png>` renders a view to PNG and exits.
enum SnapshotMode {
    @MainActor
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot") else { return }
        guard args.count > i + 2 else {
            fail("usage: --snapshot <view> <out.png>", code: 2)
        }
        let name = args[i + 1]
        let out = args[i + 2]
        switch name {
        case "content":
            render(ContentView().frame(width: 640, height: 400), to: out)
        default:
            fail("unknown snapshot view '\(name)' (supported: content)", code: 2)
        }
    }

    @MainActor
    private static func render<V: View>(_ view: V, to path: String) {
        let renderer = ImageRenderer(content: view.background(Color(nsColor: .windowBackgroundColor)))
        renderer.scale = 2
        guard let cg = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            fail("render failed", code: 1)
        }
        do {
            try png.write(to: URL(fileURLWithPath: path))
        } catch {
            fail("write failed: \(error)", code: 1)
        }
        exit(0)
    }

    private static func fail(_ message: String, code: Int32) -> Never {
        FileHandle.standardError.write(Data("EditDay: \(message)\n".utf8))
        exit(code)
    }
}
