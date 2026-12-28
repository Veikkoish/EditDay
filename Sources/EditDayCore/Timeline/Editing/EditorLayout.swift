import Foundation

/// Window geometry of the editor, as pure numbers. `ContentView` feeds these same constants to its
/// `.frame(minWidth:)` modifiers and the snapshots draw from them, so the declared window minimum
/// (`minWindowWidth` x `minWindowHeight`) provably fits and the layout cannot drift from the picture.
public enum EditorLayout {
    // MARK: Window
    public static let minWindowWidth = 1080.0, minWindowHeight = 640.0
    /// At this width and above, an open library is a split column; below it is an overlay drawer.
    public static let columnBreakpoint = 1300.0

    // MARK: Columns
    /// Width of the collapsed icon rail.
    public static let railWidth = 44.0
    /// Width of the open library (column or drawer).
    public static let libraryWidth = 276.0
    public static let dividerWidth = 1.0
    public static let leftMin = 300.0, leftIdeal = 420.0
    public static let previewMin = 300.0, previewIdeal = 388.0
    public static let inspectorMin = 260.0, inspectorIdeal = 300.0, inspectorMax = 360.0

    /// The preview's width beside an upright phone, and the more a wider video wants at the same height.
    public static func previewIdeal(_ format: Format) -> Double {
        format.fillsPhone ? previewIdeal : min(720, (previewIdeal + 290 * (format.aspect - 0.5625)).rounded())
    }

    public static func previewMax(_ format: Format) -> Double { format.fillsPhone ? 640 : 1100 }

    // MARK: Heights
    public static let headerHeight = 48.0
    /// The panels above the timeline never get shorter than this.
    public static let topMinHeight = 320.0
    public static let timelineMinHeight = 234.0, timelineMaxHeight = 390.0
    /// Height of one imported-audio row, and how many show before the rows scroll inside the timeline.
    public static let audioRowHeight = 25.0
    public static let audioRowsShown = 3

    /// Keep every lane equally tall. The lane area scrolls when the minimum no longer fits.
    public static func equalTrackHeight(available: Double, count: Int) -> Double {
        guard count > 0 else { return 24 }
        return max(24, (max(0, available) - 20 - Double(count + 1) * 3) / Double(count))
    }

    public enum LibraryMode: Equatable, Sendable {
        case collapsed, drawer, column
    }

    public struct Widths: Equatable, Sendable {
        public var mode: LibraryMode
        /// The leftmost column: the icon rail, or the library when it is a split column.
        public var rail: Double
        /// Width of the overlay drawer (0 unless `mode == .drawer`).
        public var drawer: Double
        public var left: Double
        public var preview: Double
        public var inspector: Double

        /// Everything laid side by side, dividers included.
        public var total: Double { rail + left + preview + inspector + 3 * EditorLayout.dividerWidth }
    }

    public static func mode(window: Double, libraryOpen: Bool) -> LibraryMode {
        guard libraryOpen else { return .collapsed }
        return window >= columnBreakpoint ? .column : .drawer
    }

    /// The width the three work columns and the rail need at minimum.
    public static func minContentWidth(libraryOpen: Bool, window: Double = minWindowWidth) -> Double {
        let rail = mode(window: window, libraryOpen: libraryOpen) == .column ? libraryWidth : railWidth
        return rail + leftMin + previewMin + inspectorMin + 3 * dividerWidth
    }

    /// Column widths for a window `window` points wide. Below the minimum widths they stay at their minimums.
    /// Extra room goes to the preview and inspector up to their ideals, then the left panel up to its ideal,
    /// then the inspector up to its max, and the rest to the left panel.
    public static func widths(window: Double, libraryOpen: Bool, format: Format = .vertical1080) -> Widths {
        let mode = mode(window: window, libraryOpen: libraryOpen)
        let rail = mode == .column ? libraryWidth : railWidth
        var left = leftMin, preview = previewMin, inspector = inspectorMin
        var extra = max(0, window - rail - 3 * dividerWidth - left - preview - inspector)
        func grow(_ value: inout Double, to limit: Double) {
            let give = min(extra, max(0, limit - value))
            value += give
            extra -= give
        }
        grow(&preview, to: previewIdeal(format))
        grow(&inspector, to: inspectorIdeal)
        grow(&left, to: leftIdeal)
        grow(&inspector, to: inspectorMax)
        left += extra
        return Widths(mode: mode, rail: rail, drawer: mode == .drawer ? libraryWidth : 0,
                      left: left, preview: preview, inspector: inspector)
    }

    public struct TimelineHeights: Equatable, Sendable {
        public var min: Double, ideal: Double, max: Double
        public init(min: Double, ideal: Double, max: Double) { (self.min, self.ideal, self.max) = (min, ideal, max) }
    }

    /// Timeline panel height limits. The panel never takes more than the window leaves after the header and
    /// the minimum top area; audio rows beyond `audioRowsShown` scroll inside it.
    public static func timelineHeights(window: Double, audioRows: Int) -> TimelineHeights {
        let rows = Double(max(0, audioRows))
        let room = window - headerHeight - topMinHeight
        let top = Swift.max(timelineMinHeight, Swift.min(timelineMaxHeight, room))
        let lowest = Swift.min(top, timelineMinHeight + (rows > 0 ? audioRowHeight : 0))
        let wanted = timelineMinHeight + audioRowHeight * Double(Swift.min(max(0, audioRows), audioRowsShown))
        return TimelineHeights(min: lowest, ideal: Swift.min(top, Swift.max(lowest, wanted)), max: top)
    }
    public static func leftPanelHeight(available: Double, ratio: Double) -> Double {
        let room = max(0, available.isFinite ? available : 0)
        let minimum = min(140, room / 2)
        return min(room - minimum, max(minimum, room * (ratio.isFinite ? ratio : 0.55)))
    }

    /// Fill unused timeline space, preserving the user's preferred minimum up to a 160 pt cap.
    public static func waveformHeight(available: Double, laneCount: Int, trackHeight: Double,
                                      preferred: Double, automatic: Bool = true) -> Double {
        let fixed = 20 + Double(laneCount + 2) * trackHeight + Double(laneCount + 4) * 3 + 8
        let room = max(24, available - fixed)
        return min(160, room, max(24, automatic ? room : preferred))
    }

}
