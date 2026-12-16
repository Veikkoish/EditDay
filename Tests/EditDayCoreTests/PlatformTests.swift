import EditDayCore
import Foundation
import Testing

@Suite struct PlatformTests {
    @Test func loadsAllWithValidRects() throws {
        let all = try PlatformLoader.loadAll()
        #expect(all.map(\.id) == Platform.ID.allCases)
        for p in all {
            #expect(!p.overlays.isEmpty)
            #expect(!p.source.urls.isEmpty)
            for r in p.overlays.map(\.rect) + [p.safeZone, p.video.rect] {
                #expect(r.width > 0 && r.height > 0)
                #expect(NormalizedRect.full.contains(r, tolerance: 0.001))
            }
        }
    }

    @Test func screenCanvasRoundTrip() throws {
        let p = try PlatformLoader.load(.tiktok)
        let r = NormalizedRect(x: 0.2, y: 0.3, width: 0.4, height: 0.1)
        let back = p.canvasRect(fromScreen: p.screenRect(fromCanvas: r))
        #expect(abs(back.x - r.x) < 1e-9 && abs(back.y - r.y) < 1e-9)
        #expect(abs(back.width - r.width) < 1e-9 && abs(back.height - r.height) < 1e-9)
    }

    @Test func aspectFillTrimsSides() throws {
        let p = try PlatformLoader.load(.tiktok)
        let f = p.videoFrame()
        #expect(abs(f.height - p.video.rect.height) < 1e-9)
        #expect(f.x < 0 && f.maxX > 1)
    }

    @Test func aspectFitLetterboxes() throws {
        var p = try PlatformLoader.load(.tiktok)
        p.video = .init(rect: .full, fill: .aspectFit)
        let f = p.videoFrame()
        #expect(abs(f.width - 1) < 1e-9 && f.height < 1 && f.y > 0)
    }

    /// Guide safe zones partly run under the action icons, so the zone alone is not enough: a caption there
    /// must be flagged by the shared check.
    @Test func captionUnderRightActionColumnIsFlagged() throws {
        for p in try PlatformLoader.loadAll() {
            let columns = p.overlays.filter { $0.kind == "rightColumn" }
            #expect(!columns.isEmpty, "\(p.id)")
            for o in columns {
                let c = p.canvasRect(fromScreen: o.rect)
                let caption = NormalizedRect(x: c.x - 0.1, y: c.y + c.height / 2, width: 0.13, height: 0.03)
                #expect(p.safeZoneFinding(for: caption).actionColumn > 0.01, "\(p.id) \(o.id)")
                let clear = NormalizedRect(x: c.x - 0.2, y: c.y + c.height / 2, width: 0.19, height: 0.03)
                #expect(p.safeZoneFinding(for: clear).actionColumn == 0, "\(p.id) \(o.id)")
            }
        }
    }

    /// The safe zone must clear the sides cropped by aspect fill and the full-width top/bottom UI.
    /// (The right action column is checked per caption instead: guide margins are narrower than the icons.)
    @Test func safeZoneClearsCropAndTextUI() throws {
        for p in try PlatformLoader.loadAll() {
            let visible = p.canvasRect(fromScreen: p.video.rect)
            #expect(visible.contains(p.safeZone), "\(p.id)")
            for o in p.overlays where ["statusBar", "tabs", "nav", "bottomText"].contains(o.kind) {
                #expect(!p.canvasRect(fromScreen: o.rect).intersects(p.safeZone), "\(p.id) \(o.id)")
            }
        }
    }
}
