import Foundation
import Testing
@testable import EditDayCore

@Suite struct ExportSizeTests {
    @Test func pixels() {
        #expect(CanvasShape.allCases.map { ExportSize.uhd.pixels(Format.vertical1080.shaped($0)) }
            == [PixelSize(width: 2160, height: 3840), PixelSize(width: 2160, height: 2700), PixelSize(width: 2160, height: 2160), PixelSize(width: 3840, height: 2160)])
        #expect(ExportSize.standard.pixels(.vertical1080) == PixelSize(width: 1080, height: 1920))
        #expect(ExportSize.uhd.pixels(Format(width: 2160, height: 3840, fps: 30)) == nil, "that large already")
    }

    /// Whether 4K shows more of a recording depends on how much it is enlarged at the usual size.
    @Test func whatTheFootageHas() {
        func detail(_ size: PixelSize?, _ shape: CanvasShape = .vertical, _ change: (inout Cut) -> Void = { _ in }) -> FootageDetail {
            var p = Project(id: "p", title: "p", sources: [Source(id: "a", mediaId: "a", path: "a.mp4", duration: 9, display: size, fps: 30)], cuts: [Cut(id: "c", source: "a", in: 0, out: 3)])
            p.format = p.format.shaped(shape)
            change(&p.cuts[0])
            return TimelineBuilder.build(project: p, words: nil, captions: nil, style: .default).footageDetail(p.sources)
        }
        let hd = PixelSize(width: 1920, height: 1080), uhd = PixelSize(width: 3840, height: 2160), upright = PixelSize(width: 2160, height: 3840)
        #expect(!detail(hd).gains && !detail(hd, .wide).gains && !detail(nil).gains)
        #expect(detail(upright).full == 1 && detail(uhd, .wide).full == 1)
        #expect(detail(uhd).some == 1, "a horizontal recording is enlarged to fill an upright video")
        #expect(detail(uhd) { $0.crop = Crop(mode: "fit") }.full == 1 && detail(uhd) { $0.punchIn = PunchIn(scale: 1.2) }.none == 1)
        #expect(detail(hd).sentence.contains("no more detail") && detail(upright).sentence.contains("enough"))
    }
}
