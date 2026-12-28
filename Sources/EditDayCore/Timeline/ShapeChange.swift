import Foundation

/// What giving a project another shape does to what was placed for the old one. The app and `eday format` say it before or after.
public struct ShapeChange: Sendable, Equatable {
    /// Graphics that are drawn again for the new shape.
    public var redrawn: [String] = []
    /// Own pages that place everything themselves: they keep their size and are fitted into the picture.
    public var fitted: [String] = []
    /// Overlays whose crop got the new shape.
    public var cropped: [String] = []
    /// Split screens that went from top and bottom to side by side, or back.
    public var turned: [String] = []
    /// Blender shots, which keep their picture until they are rendered again.
    public var shots: [String] = []
    public var movesCaptions = false
    /// The new rate, when that changed. All times are seconds and stay.
    public var rate: FrameRate?

    public init() {}
}

public extension Project {
    /// Another shape, rate or both, in one step.
    @discardableResult
    mutating func change(_ edit: FormatEdit, platforms: [Platform], adapts: (Cutaway) -> Bool = { _ in true }) -> ShapeChange {
        var change = edit.shape.map { reshape(to: $0, platforms: platforms, adapts: adapts) } ?? ShapeChange()
        guard let rate = edit.rate, rate.rawValue != format.fps else { return change }
        format.fps = rate.rawValue
        change.rate = rate
        change.redrawn = cutaways.filter { $0.kind == .motion && !change.fitted.contains($0.id) }.map(\.id)
        return change
    }

    /// Gives the video another shape and keeps the edit sensible in it. Positions are parts of the picture and need nothing; crops,
    /// split screens, graphics placed at an edge and the height of the captions are adapted. Times stay.
    /// `adapts` tells whether an own page lays itself out for the size it is given.
    @discardableResult
    mutating func reshape(to shape: CanvasShape, platforms: [Platform], adapts: (Cutaway) -> Bool = { _ in true }) -> ShapeChange {
        let old = format, new = format.shaped(shape)
        var change = ShapeChange()
        guard old.width != new.width || old.height != new.height else { return change }
        let zones = (old: SafeZones(format: old, platforms: platforms), new: SafeZones(format: new, platforms: platforms))
        for i in cutaways.indices {
            var item = cutaways[i]
            let frame = item.frameAspect(in: old)
            if let place = item.edgePlace(in: old) { item.transform = item.transform.map { GraphicFootprint.placed(.full, $0, at: place, edges: GraphicFootprint.edges(new)) } }
            if let side = item.placement.side, let turned = side.turned(from: old, to: new) {
                item.placement = turned.placement
                change.turned.append(item.id)
            }
            if item.kind == .motion {
                if item.params?["html"] != nil, !adapts(item) {
                    item.setOwnSize(item.ownSize ?? PixelSize(width: old.width, height: old.height), in: new)
                    change.fitted.append(item.id)
                } else { change.redrawn.append(item.id) }
            } else if let crop = TimelineBuilder.crop(item.params?["crop"]) {
                item.setCrop(crop.reshaped(by: item.frameAspect(in: new) / frame))
                change.cropped.append(item.id)
            }
            cutaways[i] = item
        }
        if var behind = typedBackground, let crop = behind.crop {
            behind.crop = crop.reshaped(by: new.aspect / old.aspect)
            typedBackground = behind
        }
        if let y = captions.centerY {
            let moved = zones.new.height(y, from: zones.old)
            change.movesCaptions = moved != y
            captions.centerY = moved
        } else { change.movesCaptions = old.fillsPhone != new.fillsPhone }
        change.shots = sources.filter { $0.blender != nil }.map(\.id)
        format = new
        return change
    }
}

extension SplitSide {
    /// Side by side in a wide video, one above the other in an upright one. Square keeps either.
    func turned(from old: Format, to new: Format) -> SplitSide? {
        if new.width > new.height, old.width <= old.height, isStacked { return self == .top ? .left : .right }
        if new.width < new.height, old.width >= old.height, !isStacked { return self == .left ? .top : .bottom }
        return nil
    }
}

public extension Cutaway {
    /// The size an own page was made for, when that is not the video's (`params.canvas`). It is fitted into the picture.
    var ownSize: PixelSize? {
        guard kind == .motion, let c = params?["canvas"], let w = c["w"]?.intValue, let h = c["h"]?.intValue,
              (2...8192).contains(w), (2...8192).contains(h), w % 2 == 0, h % 2 == 0 else { return nil }
        return PixelSize(width: w, height: h)
    }

    /// Nothing is written down when it is the video's own size.
    mutating func setOwnSize(_ size: PixelSize?, in format: Format) {
        var values = params?.objectValue ?? [:]
        values["canvas"] = size.flatMap { $0.width == format.width && $0.height == format.height ? nil : .object(["w": .int(Int64($0.width)), "h": .int(Int64($0.height))]) }
        params = .object(values)
    }

    /// Width over height of what it fills: the picture, or its part of a split screen.
    func frameAspect(in format: Format) -> Double {
        guard let split = SplitLayout(self, format: format) else { return format.aspect }
        return split.overlay.width * Double(format.width) / (split.overlay.height * Double(format.height))
    }

    /// Top or bottom, when it was put against the edge that is free in this shape.
    internal func edgePlace(in format: Format) -> GraphicPlace? {
        guard placement.side == nil, transformKeyframes?.isEmpty != false, let transform, GraphicFootprint.canPlace(.full, transform),
              let place = GraphicFootprint.place(.full, transform, edges: GraphicFootprint.edges(format)), place != .middle else { return nil }
        return place
    }

    internal mutating func setCrop(_ crop: NormalizedRect) {
        var values = params?.objectValue ?? [:]
        func rounded(_ v: Double) -> JSONValue { .number((v * 10_000).rounded(.down) / 10_000) }
        values["crop"] = .object(["x": rounded(crop.x), "y": rounded(crop.y), "w": rounded(crop.width), "h": rounded(crop.height)])
        params = .object(values)
    }
}

extension NormalizedRect {
    /// A crop for a frame `ratio` times as wide for its height: as much of the picture around the same middle, inside the picture.
    func reshaped(by ratio: Double) -> NormalizedRect {
        guard ratio.isFinite, ratio > 0, width > 0, height > 0 else { return self }
        var w = width * ratio.squareRoot(), h = height / ratio.squareRoot()
        let fit = min(1, 1 / max(w, h))
        w *= fit; h *= fit
        return NormalizedRect(x: min(max(0, midX - w / 2), 1 - w), y: min(max(0, midY - h / 2), 1 - h), width: w, height: h)
    }

    /// The largest place in this box (parts of a canvas of `canvas` width by height) for something of `aspect`, in its middle.
    func fitting(aspect: Double, canvas: Double) -> NormalizedRect {
        guard aspect > 0, canvas > 0, width > 0, height > 0 else { return self }
        let shape = width * canvas / height, w = min(1, aspect / shape) * width, h = min(1, shape / aspect) * height
        return NormalizedRect(x: midX - w / 2, y: midY - h / 2, width: w, height: h)
    }
}
