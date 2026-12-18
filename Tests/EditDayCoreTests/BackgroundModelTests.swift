import Foundation
import Testing
@testable import EditDayCore

@Suite struct BackgroundModelTests {
    private func project(_ layout: LayoutKind, _ background: ProjectBackground?) -> Project {
        var p = Project.new(id: "p", title: "p", layout: layout)
        p.typedBackground = background
        return p
    }

    private func timeline(_ p: Project) -> RenderTimeline {
        TimelineBuilder.build(project: p, words: nil, captions: nil, style: CaptionStyle())
    }

    @Test func onlyCutoutGetsABackground() {
        let image = ProjectBackground(kind: .image, asset: "assets/background/x.png")
        #expect(timeline(project(.abRoll, image)).background == nil)
        #expect(timeline(project(.cutout, nil)).background == nil)
        #expect(timeline(project(.cutout, image)).background
            == .init(kind: .image, asset: "assets/background/x.png", loops: false))
        let motion = ProjectBackground(kind: .motion, motion: .init(template: "t"))
        #expect(timeline(project(.cutout, motion)).background == nil)
        var rendered = motion
        rendered.asset = "assets/motion/abc.mov"
        #expect(timeline(project(.cutout, rendered)).background?.loops == true)
    }

    @Test func invalidCropIsDropped() {
        let b = ProjectBackground(kind: .video, asset: "v.mov", crop: NormalizedRect(x: 0.9, y: 0, width: 0.5, height: 1))
        #expect(timeline(project(.cutout, b)).background == .init(kind: .video, asset: "v.mov", loops: true))
    }

    @Test func oldTimelineJSONDecodesWithoutBackground() throws {
        let json = #"{"width":1080,"height":1920,"fps":30,"segments":[],"captions":[]}"#
        let t = try JSONDecoder().decode(RenderTimeline.self, from: Data(json.utf8))
        #expect(t.background == nil)
        #expect(!String(decoding: try JSONEncoder().encode(t), as: UTF8.self).contains("background"))
    }

    @Test func unknownKeysAndKindsRoundTrip() throws {
        let json = #"{"kind":"shader","blur":3,"motion":{"template":"t","ease":"in"}}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        var p = Project.new(id: "p", title: "p", layout: .cutout)
        p.background = value
        let typed = try #require(p.typedBackground)
        #expect(typed.knownKind == nil && typed.extras["blur"] != nil && typed.motion?.extras["ease"] == .string("in"))
        p.typedBackground = typed
        #expect(p.background?["blur"] == value["blur"] && p.background?["motion"]?["ease"] == .string("in"))
    }
}
