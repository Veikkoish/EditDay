import EditDayCore
import EditDayGraphics
import Foundation

/// What a `text-card` keeps in its `params` besides the template's values (ADR 0062). All of it is optional: a card without any is drawn
/// by the page it was made with, as it always was.
///
/// - `centered`: the text box is centered on the picture instead of on the safe box.
/// - `plainIn`, `plainOut`: without the card's own soft fade at that end, so that no animation means none.
/// - `values.width` (percent of the picture) and `values.align`.
/// - `look`: the background and the outline of the letters (ADR 0066).
public enum TextCard {
    public static let template = "text-card"
    static let boxPage = "text-box"
    /// The settings behind the letters, in the order shown. Without them a card has the look it always had.
    static let look = ["box", "boxColor", "boxOpacity", "boxRadius", "boxPadding", "outlineWidth", "outlineColor"]
    public static let widths = 10.0...100.0
    public static let sizes = 8.0...400.0

    public static func isCard(_ cutaway: Cutaway) -> Bool {
        cutaway.kind == .motion && cutaway.params?["template"]?.stringValue == template
    }

    /// Whether the page with a box of its own draws it.
    static func hasOwnBox(_ params: [String: JSONValue]) -> Bool {
        let values = params["values"]?.objectValue ?? [:]
        // The older page knows `box`, but nothing else of the look.
        return params["centered"] == .bool(true) || values["width"] != nil || values["align"] != nil
            || look.dropFirst().contains { values[$0] != nil }
    }

    /// The outline as drawn, percent of the letter size: without one of its own, a card has an outline only when it has no box.
    public static func outlineWidth(_ values: JSONValue?) -> Double {
        values?["outlineWidth"]?.doubleValue ?? (values?["box"] == .bool(true) ? 0 : 9)
    }

    /// Whether `cutaway` can come in or go out like that: only text is typed, and only as it comes in.
    public static func allows(_ kind: OverlayAnimationKind?, _ end: OverlayEnd, on cutaway: Cutaway) -> Bool {
        kind != .type || (end == .in && isCard(cutaway))
    }

    /// When the first letter of a typed card is there, in seconds of its movie, and how long after it the last one is. Nil = not typed.
    /// `duration`: that of the movie. The start follows the left edge of the clip, so that a trimmed one still types from its first letter.
    static func typing(_ cutaway: Cutaway, duration: Double) -> (start: Double, seconds: Double)? {
        guard isCard(cutaway), let animation = cutaway.animateIn, animation.kind == .type, animation.isDrawn else { return nil }
        let start = max(0, cutaway.mediaOffset), shown = cutaway.manualRange.map { $0.upperBound - $0.lowerBound } ?? duration - start
        func rounded(_ seconds: Double) -> Double { (seconds * 1000).rounded() / 1000 }
        return (rounded(start), rounded(OverlayMotion(in: animation, out: cutaway.animateOut).seconds(duration: shown).in))
    }

    static func key(_ end: OverlayEnd) -> String { end == .in ? "plainIn" : "plainOut" }

    static func isPlain(_ params: [String: JSONValue], _ end: OverlayEnd) -> Bool { params[key(end)] == .bool(true) }

    /// True for a card that still fades by itself at an end where nothing is chosen: one from before "None" meant none.
    public static func hasSoftEnd(_ cutaway: Cutaway, _ end: OverlayEnd) -> Bool {
        isCard(cutaway) && cutaway[animation: end] == nil && !isPlain(cutaway.params?.objectValue ?? [:], end)
    }

    static func setPlain(_ cutaway: inout Cutaway, _ end: OverlayEnd) {
        guard isCard(cutaway), var params = cutaway.params?.objectValue else { return }
        params[key(end)] = .bool(true)
        cutaway.params = .object(params)
    }

    static func pageValues(_ values: JSONValue, params: [String: JSONValue], safeBox: NormalizedRect) -> JSONValue {
        var all = values.objectValue ?? [:]
        let centered = params["centered"] == .bool(true)
        all["boxCenter"] = .number(centered ? 0.5 : safeBox.x + safeBox.width / 2)
        if !centered { all["legacyFit"] = .bool(true) }
        return .object(all)
    }

    /// `params` of a card made now: centered on the picture, there from its first frame to its last, with a width that can be dragged.
    public static func fresh(_ params: JSONValue, inputs: RenderInputs) -> JSONValue {
        guard var all = params.objectValue, all["template"]?.stringValue == template else { return params }
        for name in ["centered", key(.in), key(.out)] where all[name] == nil { all[name] = .bool(true) }
        var values = all["values"]?.objectValue ?? [:]
        if values["width"] == nil { values["width"] = .number((safeBox(nil, inputs).width * 1000).rounded() / 10) }
        all["values"] = .object(values)
        return .object(all)
    }

    static func safeBox(_ cutaway: Cutaway?, _ inputs: RenderInputs) -> NormalizedRect {
        SafeArea.motionBox(in: cutaway.flatMap { SplitLayout($0, format: inputs.project.format) }, captionPlacement: inputs.captionPlacement,
                           style: inputs.drawnStyle, zones: inputs.zones)
    }

    /// Where the text box is, in fractions of the picture (or of the card's part of a split screen).
    public struct Box: Equatable, Sendable {
        public var center: Double
        public var width: Double
        public var align: String
    }

    public static func box(_ cutaway: Cutaway, params: JSONValue? = nil, inputs: RenderInputs) -> Box {
        let params = params ?? cutaway.params, safe = safeBox(cutaway, inputs)
        return Box(center: params?["centered"] == .bool(true) ? 0.5 : safe.x + safe.width / 2,
                   width: params?["values"]?["width"]?.doubleValue.map { $0 / 100 } ?? safe.width,
                   align: params?["values"]?["align"]?.stringValue ?? "center")
    }

    /// The middle of the text box, in fractions of the page. How high the text is only the page knows; one at the top or the bottom counts as
    /// the lines that were typed.
    static func middle(_ cutaway: Cutaway, inputs: RenderInputs) -> (x: Double, y: Double) {
        let safe = safeBox(cutaway, inputs), values = cutaway.params?["values"], format = inputs.project.format
        let page = SplitLayout(cutaway, format: format)?.overlaySize(format) ?? (format.width, format.height)
        let lines = Double((values?["text"]?.stringValue ?? "").split(separator: "\n", omittingEmptySubsequences: false).count)
        let size = (values?["size"]?.doubleValue ?? 96) / max(1, format.aspect) * Double(page.0) / 1080 / Double(max(1, page.1))
        let padding = values?["box"] == .bool(true) ? 1.2 * (values?["boxPadding"]?.doubleValue ?? 50) / 100 : 0
        let half = (max(1, lines) * 1.12 + padding) * size / 2
        let y = switch values?["position"]?.stringValue {
        case "top": min(safe.y + half, safe.y + safe.height / 2)
        case "lower-third": max(safe.maxY - half, safe.y + safe.height / 2)
        default: safe.y + safe.height / 2
        }
        return (box(cutaway, inputs: inputs).center, y)
    }

    /// How far the box is right of the middle of its part of the picture when the saved x is 0: 0 for a centered card. An editor adds it, so
    /// that 0 % is the middle for every card.
    public static func offset(_ cutaway: Cutaway, scale: Double, inputs: RenderInputs) -> Double {
        let part = SplitLayout(cutaway, format: inputs.project.format)?.overlay.width ?? 1
        return (box(cutaway, inputs: inputs).center - 0.5) * part * scale
    }

    /// A size as seen: the text's own times the overlay's.
    public static func shownSize(_ cutaway: Cutaway, params: JSONValue? = nil) -> Double {
        ((params ?? cutaway.params)?["values"]?["size"]?.doubleValue ?? 96) * scale(cutaway)
    }

    /// The overlay's saved size. While it is animated there is no single one, and the text's own counts.
    public static func scale(_ cutaway: Cutaway) -> Double {
        guard cutaway.transformKeyframes?.isEmpty != false, let transform = cutaway.transform, transform.isValid else { return 1 }
        return transform.scale
    }

    /// `values.size` that is seen as `shown`.
    public static func size(shown: Double, _ cutaway: Cutaway) -> Double {
        (min(sizes.upperBound, max(sizes.lowerBound, shown / scale(cutaway))) * 100).rounded() / 100
    }

    public static func setting(_ params: JSONValue?, _ name: String, _ value: JSONValue?) -> JSONValue {
        var all = params?.objectValue ?? [:], values = all["values"]?.objectValue ?? [:]
        values[name] = value
        all["values"] = .object(values)
        return .object(all)
    }
}

/// Dragging a side of the text box. The text keeps its size and wraps anew. Centered text widens to both sides and so stays centered; left
/// and right aligned text keeps the other edge.
public struct TextBoxResize: Equatable, Sendable {
    public enum Side: Sendable { case left, right }
    /// `values.width`, percent.
    public var width: Double
    /// What to add to the overlay's x.
    public var x: Double

    /// `text`: the text as drawn, in fractions of the page. `dx`: how far the side moved, in canvas fractions. `part`: the page's
    /// width on the canvas.
    public init(text: NormalizedRect, box: TextCard.Box, side: Side, dx: Double, scale: Double, part: Double = 1) {
        let unit = max(1e-6, part * scale), outward = (side == .right ? dx : -dx) / unit
        // From the text, not from the wider box around it, so that it wraps as soon as the side goes in. A hair wider than the line.
        let start = text.width + 0.002, wanted = start + (box.align == "center" ? 2 : 1) * outward
        let fraction = min(TextCard.widths.upperBound / 100, max(TextCard.widths.lowerBound / 100, wanted))
        width = (fraction * 100_000).rounded() / 1000
        if box.align == "center" { x = 0 } else {
            let center = side == .right ? text.x + fraction / 2 : text.maxX - fraction / 2
            // Left aligned text starts at the box's left edge, so a hair more on the free side does not move it.
            x = (center - box.center) * unit
        }
    }
}
