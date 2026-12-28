import Foundation
import Testing
@testable import EditDayCore

@Suite struct CanvasShapeTests {
    private static func format(_ shape: CanvasShape) -> Format { Format.vertical1080.shaped(shape) }
    private static func zones(_ shape: CanvasShape) throws -> SafeZones { SafeZones(format: format(shape), platforms: try PlatformLoader.loadAll()) }

    @Test func namesAndSizes() {
        #expect(CanvasShape(text: " 16X9 ") == .wide && CanvasShape(text: "Square") == .square && CanvasShape(text: "4:5") == .portrait)
        #expect(CanvasShape(text: "3:2") == nil && CanvasShape(text: "") == nil)
        #expect(Self.format(.vertical) == .vertical1080)
        for shape in CanvasShape.allCases {
            let format = Self.format(shape), preview = format.previewSize
            #expect(format.shape == shape && min(format.width, format.height) == 1080)
            #expect(preview.width * format.height == preview.height * format.width, "\(shape) keeps its shape in the preview")
            #expect(preview.width % 2 == 0 && preview.height % 2 == 0 && abs(Double(preview.width * preview.height) / 518_400 - 1) < 0.02)
        }
        #expect(Format(width: 3840, height: 2160, fps: 30).shape == .wide)
        let odd = Format(width: 1000, height: 700, fps: 30)
        #expect(odd.shape == nil && odd.previewSize.width % 2 == 0 && abs(Double(odd.previewSize.width) / Double(odd.previewSize.height) - 10.0 / 7) < 0.01)
        #expect(Self.format(.vertical).fillsPhone && !Self.format(.portrait).fillsPhone && Format(width: 1080, height: 2340, fps: 30).fillsPhone)
    }

    /// The letters are as many pixels in every shape, and the caption lies in what is free there.
    @Test func captions() throws {
        let style = CaptionStyle.default, vertical = try Self.zones(.vertical)
        #expect(style.drawn(on: .vertical1080) == style && vertical.height(0.7, from: vertical) == 0.7 && vertical.height(0.123456, from: vertical) == 0.123456)
        #expect(SafeArea.captionPlacement(style: style, zones: vertical) == SafeArea.captionPlacement(style: style, platforms: try PlatformLoader.loadAll()))
        for shape in CanvasShape.allCases {
            let format = Self.format(shape), zones = try Self.zones(shape)
            #expect(abs(style.drawn(on: format).size * Double(format.height) - style.size * 1920) < 1e-9)
            #expect(zones.hasPhones == (shape == .vertical))
            var last = 0.0
            for y in stride(from: 0.1, through: 0.9, by: 0.1) {
                var placed = style.drawn(on: format)
                placed.centerY = zones.height(y, from: vertical)
                #expect(placed.centerY >= last)
                last = placed.centerY
                let box = SafeArea.captionPlacement(style: placed, zones: zones).box
                #expect(box.y >= 0 && box.maxY <= 1 && box.x >= 0 && box.maxX <= 1)
                if shape != .vertical { #expect(box.x >= 0.05 - 1e-9 && box.maxX <= 0.95 + 1e-9 && box.y >= 0.05 - 1e-9 && box.maxY <= 0.95 + 1e-9) }
            }
            for y in stride(from: 0.2, through: 0.7, by: 0.1) { #expect(abs(vertical.height(zones.height(y, from: vertical), from: zones) - y) < 0.002, "there and back") }
        }
    }

    /// Edges of a split screen lie on whole pixels of the small preview, or the parts would show a seam.
    @Test func splitScreens() throws {
        for shape in CanvasShape.allCases {
            let format = Self.format(shape), preview = format.previewSize
            for side in SplitSide.allCases {
                for share in [0.3, 0.37, 0.5, 0.63, 0.7] {
                    var clip = Cutaway(id: "k", start: .t(0), end: .t(1), kind: .photo)
                    clip.setSplit(side, SplitSettings(share: share, gap: 0.01))
                    let split = try #require(SplitLayout(clip, format: format))
                    for box in [split.overlay, split.speaker] {
                        for (edge, length) in [(box.x, preview.width), (box.maxX, preview.width), (box.y, preview.height), (box.maxY, preview.height)] {
                            let pixel = edge * Double(length)
                            #expect(abs(pixel - pixel.rounded()) < 1e-6, "\(shape) \(side) \(share): \(pixel)")
                        }
                    }
                }
            }
        }
    }

    @Test func windowColumns() {
        for shape in CanvasShape.allCases {
            let format = Self.format(shape)
            for window in [900.0, 1080, 1299, 1300, 1512, 1920] {
                for open in [false, true] {
                    let w = EditorLayout.widths(window: window, libraryOpen: open, format: format)
                    if window >= 1080 { #expect(abs(w.total - window) < 1e-6) }
                    #expect(w.left >= EditorLayout.leftMin && w.inspector >= EditorLayout.inspectorMin)
                    #expect(w.preview >= EditorLayout.previewMin && w.preview <= EditorLayout.previewMax(format))
                }
            }
        }
        #expect(EditorLayout.widths(window: 1512, libraryOpen: true, format: Self.format(.wide)).preview > 600)
        #expect(EditorLayout.widths(window: 1512, libraryOpen: true) == EditorLayout.widths(window: 1512, libraryOpen: true, format: .vertical1080))
    }

    @Test func crops() {
        let full = 9.0 / 16, crop = NormalizedRect(x: 0.1, y: 0.1, width: 0.3375, height: 0.8)
        for shape in CanvasShape.allCases {
            let ratio = shape == .vertical ? 1 : Self.format(shape).aspect / full, moved = crop.reshaped(by: ratio)
            #expect(abs(moved.width / moved.height - crop.width / crop.height * ratio) < 1e-9)
            #expect(moved.x >= 0 && moved.y >= 0 && moved.maxX <= 1 + 1e-9 && moved.maxY <= 1 + 1e-9)
        }
        let middle = NormalizedRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2).reshaped(by: 1.5)
        #expect(abs(middle.midX - 0.5) < 1e-9 && abs(middle.width * middle.height - 0.04) < 1e-9)
        let fitted = NormalizedRect.full.fitting(aspect: 9.0 / 16, canvas: 16.0 / 9)
        #expect(abs(fitted.width - 81.0 / 256) < 1e-9 && fitted.height == 1 && abs(fitted.midX - 0.5) < 1e-9)
    }

    @Test func graphicEdges() {
        let small = OverlayTransform(scale: 0.4)
        for shape in CanvasShape.allCases {
            let edges = GraphicFootprint.edges(Self.format(shape))
            for place in [GraphicPlace.top, .middle, .bottom] {
                let moved = GraphicFootprint.placed(.full, small, at: place, edges: edges), rect = GraphicFootprint.rect(.full, moved)
                #expect(GraphicFootprint.place(.full, moved, edges: edges) == place)
                #expect(rect.y >= edges.lowerBound - 1e-9 && rect.maxY <= edges.upperBound + 1e-9)
            }
        }
    }

    // MARK: - Changing it

    private func project() -> Project {
        func clip(_ id: String, _ kind: CutawayKind, _ params: [String: JSONValue] = [:]) -> Cutaway {
            var c = Cutaway(id: id, start: .t(0), end: .t(1), kind: kind, asset: "assets/\(id)", params: .object(params))
            c.manualRange = 0.4...2.4
            return c
        }
        let crop: JSONValue = .object(["x": .number(0.1), "y": .number(0.1), "w": .number(0.3375), "h": .number(0.8)])
        var split = clip("split", .photo), low = clip("low", .motion, ["template": .string("text-card")])
        split.setSplit(.top, SplitSettings(share: 0.4))
        low.transform = GraphicFootprint.placed(.full, OverlayTransform(scale: 0.4), at: .bottom, edges: GraphicFootprint.edges(.vertical1080))
        var pip = clip("pip", .photo)
        pip.transform = OverlayTransform(x: 0.2, y: -0.1, scale: 0.5)
        var p = Project(id: "p", title: "p")
        p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 3.21), Cut(id: "c2", source: "a", in: 4, out: 6)]
        p.cutaways = [clip("photo", .photo, ["crop": crop]), split, low, pip, clip("own", .motion, ["html": .string("assets/own.html")])]
        p.captions.centerY = 0.6
        return p
    }

    @Test func changesWhatNeedsIt() throws {
        let platforms = try PlatformLoader.loadAll()
        for shape in CanvasShape.allCases.dropFirst() {
            var p = project()
            let old = p, change = p.reshape(to: shape, platforms: platforms) { $0.id != "own" }
            #expect(p.format == Self.format(shape) && p.cuts == old.cuts)
            #expect(change.redrawn == ["low"] && change.fitted == ["own"] && change.cropped == ["photo"] && change.movesCaptions)
            #expect(change.turned == (shape == .wide ? ["split"] : []) && p.cutaways[1].placement == (shape == .wide ? .left : .top))
            #expect(p.cutaways[1].split == old.cutaways[1].split && p.cutaways[3] == old.cutaways[3], "a place in the picture stays")
            #expect(p.cutaways.map(\.manualRange) == old.cutaways.map(\.manualRange))
            let crop = try #require(TimelineBuilder.crop(p.cutaways[0].params?["crop"]))
            #expect(abs(crop.width / crop.height / (0.3375 / 0.8) - p.format.aspect / old.format.aspect) < 0.002)
            #expect(GraphicFootprint.place(.full, try #require(p.cutaways[2].transform), edges: GraphicFootprint.edges(p.format)) == .bottom)
            #expect(p.cutaways[4].ownSize == PixelSize(width: 1080, height: 1920))
            #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)) == p)

            // Fitted into the picture, never stretched or cut off.
            let shown = TimelineBuilder.mapCutaways([p.cutaways[4]], words: nil, map: TimelineMap(cuts: p.cuts), talentSourceId: "a", format: p.format).kept
            let box = try #require(shown.first).placement.box
            #expect(abs(box.width * p.format.aspect / box.height - 9.0 / 16) < 1e-6 && box.maxX <= 1 && box.maxY <= 1)

            p.reshape(to: .vertical, platforms: platforms) { $0.id != "own" }
            #expect(p.format == old.format && p.cutaways[4].ownSize == nil && p.cutaways[1].placement == .top)
            #expect(abs(try #require(p.captions.centerY) - 0.6) < 0.002)
        }
    }

    @Test func theSameShapeChangesNothing() throws {
        var p = project()
        let old = p
        #expect(p.reshape(to: .vertical, platforms: try PlatformLoader.loadAll()) == ShapeChange() && p == old)
    }
}
