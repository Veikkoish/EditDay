import AppKit
import CoreGraphics
import EditDayCore
import Foundation

/// Installed caption fonts: the family list for the picker, the check Pipeline validates against, and the lookup
/// the rasterizer uses. "SF Pro Rounded" is the system rounded design and always counts as installed.
public enum CaptionFonts {
    public static let systemRounded = "SF Pro Rounded"

    /// Families offered first when installed, in this order.
    public static let curated = [systemRounded, "Helvetica Neue", "Avenir Next", "Georgia", "Impact",
                                 "Futura", "Arial Rounded MT Bold", "Marker Felt"]

    /// Installed font families, sorted, without hidden `.`-prefixed system families; includes `systemRounded`.
    public static func installedFamilies() -> [String] {
        var all = Set(NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") })
        all.insert(systemRounded)
        return all.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// The curated families that are installed (in curated order).
    public static func installedCurated() -> [String] {
        let all = Set(installedFamilies())
        return curated.filter(all.contains)
    }

    /// True for the system rounded font, an installed family, or an installed font name (e.g. a PostScript name).
    public static func isInstalled(_ name: String) -> Bool {
        if name == systemRounded { return true }
        if NSFontManager.shared.availableFontFamilies.contains(name) { return true }
        return NSFont(name: name, size: 12) != nil
    }

    /// A font of `family` (or a font name) at the style's weight; nil when not installed.
    static func font(family: String, weight: String, size: CGFloat) -> NSFont? {
        let manager = NSFontManager.shared
        if manager.availableFontFamilies.contains(family),
           let font = manager.font(withFamily: family, traits: [], weight: managerWeight(weight), size: size) {
            return font
        }
        return NSFont(name: family, size: size)
    }

    /// `NSFontManager` weights run 0...15 (5 = regular, 9 = bold).
    private static func managerWeight(_ name: String) -> Int {
        switch name.lowercased() {
        case "ultralight": 1
        case "thin": 2
        case "light": 3
        case "regular": 5
        case "medium": 6
        case "semibold": 8
        case "bold": 9
        case "heavy": 10
        case "black": 12
        default: 8
        }
    }

    private static let swatchRasterizer = CaptionRasterizer()

    /// A small preview of `style` for galleries: `text` centered on a transparent `side`×`side` pixel canvas
    /// (font size is 3.5x `style.size` of that side so it reads in a small tile).
    public static func swatch(style: CaptionStyle, text: String, side: Int) -> CGImage {
        var s = style
        s.centerY = 0.5
        s.size = min(0.3, style.size * 3.5)  // a tile is far smaller than a phone: scale the look up, keep proportions
        s.maxWidth = 0.9
        let canvas = CGSize(width: side, height: side)
        let placement = LayerPlacement(box: NormalizedRect(x: 0, y: 0, width: 1, height: 1), fit: .contain)
        return swatchRasterizer.canvasImage(text: text, style: s, placement: placement, canvas: canvas)
    }
}
