import AppKit
import SwiftUI

/// Surface ladder and accent (docs/DESIGN.md), charcoal-black ground (neutral, no tint), copper accent from a finished PCB.
/// Each surface step is one notch lighter.
enum Surface {
    /// Window, timeline canvas, header, rails.
    static let canvas = dynamic(dark: 0x0C0C0D, light: 0xE4E4E6)
    /// Content panels (left, preview, inspector).
    static let panel = dynamic(dark: 0x151516, light: 0xF2F2F3)
    /// Cards, fields, selected rows.
    static let raised = dynamic(dark: 0x1E1E20, light: 0xFFFFFF)
    /// Hairline between panels.
    static let line = Color.primary.opacity(0.08)
    static let accent = dynamic(dark: 0xE08A5E, light: 0xB5552A)

    fileprivate static func dynamic(dark: UInt32, light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// Timeline lane colors, one hue per kind of thing so they never compete with the copper accent (selection only).
enum Lane {
    /// Picture (V1): steel blue, like a back-copper layer.
    static let picture = Surface.dynamic(dark: 0x4F86A8, light: 0x2F6A8F)
    /// Captions: silkscreen white.
    static let caption = Surface.dynamic(dark: 0xE4E1D0, light: 0x6B6850)
    /// Photo overlays: gold plating.
    static let photo = Surface.dynamic(dark: 0xCDA349, light: 0x9A7512)
    /// Video overlays.
    static let video = Surface.dynamic(dark: 0x8C7BD0, light: 0x5E4DAA)
    /// Motion graphics.
    static let motion = Surface.dynamic(dark: 0xC9709C, light: 0x9B3F6F)
    /// Audio and waveforms: mint.
    static let audio = Surface.dynamic(dark: 0x5BC9A6, light: 0x1F8F6F)
}
