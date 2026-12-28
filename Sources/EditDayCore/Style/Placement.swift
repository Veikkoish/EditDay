import CoreGraphics
import Foundation

/// Where a render layer (caption, cutaway) goes on the canvas.
public struct LayerPlacement: Codable, Sendable, Equatable, Hashable {
    /// `contain` = shrink to fit; `cover` = fill + crop.
    public enum Fit: String, Codable, Sendable { case contain, cover }
    /// CANVAS space, top-left origin.
    public var box: NormalizedRect
    public var fit: Fit

    public init(box: NormalizedRect, fit: Fit) { self.box = box; self.fit = fit }

    public static let fullFrame = LayerPlacement(box: .full, fit: .cover)
}

public enum SafeArea {
    /// ∩ platforms' `safeZone`, minus the `rightColumn` overlays whose canvas y-range overlaps
    /// [centerY − size, centerY + size], made symmetric around x = 0.5, inset by `margin`. Computed from the platform data (ADR 0016).
    /// `centerY` is first clamped into the intersected safe zone, since that is where the caption will be drawn.
    /// With no platforms the box is the full canvas inset by `margin`; an empty intersection gives a zero-size box.
    public static func captionPlacement(style: CaptionStyle, platforms: [Platform], margin: Double = 0.01) -> LayerPlacement {
        var minX = 0.0, minY = 0.0, maxX = 1.0, maxY = 1.0
        for p in platforms {
            minX = max(minX, p.safeZone.x); maxX = min(maxX, p.safeZone.maxX)
            minY = max(minY, p.safeZone.y); maxY = min(maxY, p.safeZone.maxY)
        }
        let center = min(max(style.centerY, minY), max(minY, maxY))
        let bandTop = center - style.size, bandBottom = center + style.size
        for p in platforms {
            for overlay in p.overlays where overlay.kind == "rightColumn" {
                let o = p.canvasRect(fromScreen: overlay.rect)
                if o.y < bandBottom && bandTop < o.maxY { maxX = min(maxX, o.x) }
            }
        }
        // Symmetric around the canvas center, so captions look centered; the tighter side sets the width.
        let half = max(0, min(0.5 - minX, maxX - 0.5))
        minX = 0.5 - half; maxX = 0.5 + half
        let width = max(0, maxX - minX - 2 * margin), height = max(0, maxY - minY - 2 * margin)
        return LayerPlacement(box: NormalizedRect(x: minX + margin, y: minY + margin, width: width, height: height),
                              fit: .contain)
    }

    /// CANVAS-space box motion graphics must stay inside: from the platforms' shared safe top down to 0.02 above the
    /// caption card (`centerY − size`, the band `captionPlacement` uses). The x range is the safe intersection,
    /// clipped by every `rightColumn` overlay that overlaps that y range, inset by `margin`.
    public static func motionBox(captionPlacement: LayerPlacement, style: CaptionStyle, platforms: [Platform],
                                 margin: Double = 0.01) -> NormalizedRect {
        var minX = 0.0, minY = 0.0, maxX = 1.0, maxY = 1.0
        for p in platforms {
            minX = max(minX, p.safeZone.x); maxX = min(maxX, p.safeZone.maxX)
            minY = max(minY, p.safeZone.y); maxY = min(maxY, p.safeZone.maxY)
        }
        let caption = captionPlacement.box
        let center = min(max(style.centerY, caption.y), max(caption.y, caption.maxY))
        let top = minY + margin
        let bottom = max(top, min(maxY - margin, center - style.size - 0.02))
        for p in platforms {
            for overlay in p.overlays where overlay.kind == "rightColumn" {
                let o = p.canvasRect(fromScreen: overlay.rect)
                if o.y < bottom && top < o.maxY { maxX = min(maxX, o.x) }
            }
        }
        return NormalizedRect(x: minX + margin, y: top, width: max(0, maxX - minX - 2 * margin), height: bottom - top)
    }

    public static func captionPlacement(style: CaptionStyle, zones: SafeZones) -> LayerPlacement {
        captionPlacement(style: style, platforms: zones.platforms, margin: zones.margin)
    }

    /// The box for motion graphics, in the whole picture or (fractions of) its part of a split screen.
    public static func motionBox(in split: SplitLayout?, captionPlacement: LayerPlacement, style: CaptionStyle, zones: SafeZones) -> NormalizedRect {
        guard let split else { return motionBox(captionPlacement: captionPlacement, style: style, platforms: zones.platforms, margin: zones.margin) }
        return motionBox(in: split, captionPlacement: captionPlacement, style: style, platforms: zones.platforms, margin: zones.margin)
    }

    /// Room a graphic in a part of a split screen needs, as a part of the canvas's height: two lines of text.
    static let leastPartHeight = 0.1

    /// The same for a graphic in its part of a split screen, in fractions of that part: clear of the captions, which sit on the
    /// seam between a top and a bottom part and otherwise where they always are.
    public static func motionBox(in split: SplitLayout, captionPlacement: LayerPlacement, style: CaptionStyle, platforms: [Platform],
                                 margin: Double = 0.01) -> NormalizedRect {
        var style = style, free = split.overlay
        if let seam = split.seam {
            style.centerY = seam
            let caption = SafeArea.captionPlacement(style: style, platforms: platforms).box
            let center = min(max(seam, caption.y), max(caption.y, caption.maxY)), room = style.size + 0.02
            let above = NormalizedRect(x: 0, y: 0, width: 1, height: max(0, center - room))
            let below = NormalizedRect(x: 0, y: center + room, width: 1, height: max(0, 1 - center - room))
            free = free.clipped(to: split.side == .top ? above : below)
        } else {
            free = free.clipped(to: motionBox(captionPlacement: captionPlacement, style: style, platforms: platforms, margin: margin))
        }
        // A small part at the very bottom lies under the platforms' titles. Text squeezed to nothing would be worse.
        let safe = platforms.reduce(free) { $0.clipped(to: $1.safeZone.inset(by: margin)) }
        if safe.height >= leastPartHeight {
            free = safe
        } else {
            for p in platforms { free = free.clipped(to: NormalizedRect(x: p.safeZone.x + margin, y: 0, width: p.safeZone.width - 2 * margin, height: 1)) }
        }
        for p in platforms {
            for overlay in p.overlays where overlay.kind == "rightColumn" {
                let o = p.canvasRect(fromScreen: overlay.rect)
                if o.y < free.maxY, free.y < o.maxY { free.width = max(0, min(free.maxX, o.x - margin) - free.x) }
            }
        }
        return free.clipped(to: split.overlay.inset(by: margin)).within(split.overlay)
    }

    /// Frame of a caption bitmap of `imagePixels` on `canvas`: centered in the box horizontally, vertical center at
    /// `centerY` (the style's) clamped so the frame stays inside the box. The origin is rounded to whole pixels.
    public static func captionFrame(imagePixels: CGSize, centerY: Double, placement: LayerPlacement,
                                    canvas: CGSize) -> NormalizedRect {
        let W = Double(canvas.width), H = Double(canvas.height)
        guard W > 0, H > 0 else { return NormalizedRect(x: 0, y: 0, width: 0, height: 0) }
        let w = Double(imagePixels.width), h = Double(imagePixels.height)
        let b = placement.box
        func origin(_ ideal: Double, size: Double, lo: Double, hi: Double) -> Double {
            let minO = lo.rounded(.up), maxO = (hi - size).rounded(.down)
            // Larger than the box: center it on the box.
            guard minO <= maxO else { return ((lo + hi - size) / 2).rounded() }
            return min(max(ideal.rounded(), minO), maxO)
        }
        let x = origin((b.x + b.width / 2) * W - w / 2, size: w, lo: b.x * W - 1e-6, hi: b.maxX * W + 1e-6)
        let y = origin(centerY * H - h / 2, size: h, lo: b.y * H - 1e-6, hi: b.maxY * H + 1e-6)
        return NormalizedRect(x: x / W, y: y / H, width: w / W, height: h / H)
    }

    /// CANVAS-space rect an image of `imageAspect` (pixel width / height) must be drawn in to cover `box`,
    /// centered. It extends past `box` on one axis. `canvasAspect` is the canvas pixel width / height.
    public static func coverRect(imageAspect: Double, box: NormalizedRect, canvasAspect: Double) -> NormalizedRect {
        guard imageAspect > 0, canvasAspect > 0, box.width > 0, box.height > 0 else { return box }
        let boxAspect = box.width * canvasAspect / box.height
        var w = box.width, h = box.height
        if imageAspect > boxAspect {
            w = box.height * imageAspect / canvasAspect
        } else {
            h = box.width * canvasAspect / imageAspect
        }
        return NormalizedRect(x: box.x + (box.width - w) / 2, y: box.y + (box.height - h) / 2, width: w, height: h)
    }
}
