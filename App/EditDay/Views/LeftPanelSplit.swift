import AppKit
import EditDayCore
import SwiftUI

/// The open work panels (`PanelArrangement`): side by side when the column is wide enough for both, stacked otherwise.
struct LeftPanelSplit: View {
    let model: ProjectModel
    var scrollable = true
    @AppStorage("leftPanelSplitRatio") private var ratio = 0.55
    @AppStorage("leftPanelColorRatio") private var colorRatio = 0.7
    @AppStorage("leftPanelColumnRatio") private var columnRatio = 0.5
    @State private var dragStart: Double?

    /// Each panel needs this much width to stay usable side by side.
    private static let sideMin = 280.0, handle = 6.0

    var body: some View {
        GeometryReader { geo in
            let shown = panels.open, two = shown.count > 1, side = two && geo.size.width >= 2 * Self.sideMin + Self.handle
            let room = max(0, (side ? geo.size.width : geo.size.height) - Self.handle)
            let first = side ? min(room - Self.sideMin, max(Self.sideMin, room * columnRatio))
                : EditorLayout.leftPanelHeight(available: room, ratio: stackedRatio.wrappedValue)
            // One layout that turns, and panels known by what they are: a text being written stays when the column gets wider or
            // narrower, another shape of the video changes the widths, or a second panel opens.
            let layout = side ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                ForEach(shown) { panel in
                    let fixed = two && panel == shown.first
                    WorkPanel(panel: panel, model: model, scrollable: scrollable)
                        .frame(width: fixed && side ? first : nil, height: fixed && !side ? first : nil)
                        .frame(maxWidth: fixed && side ? nil : .infinity, maxHeight: fixed && !side ? nil : .infinity)
                    if fixed { side ? AnyView(columnHandle(room, first)) : AnyView(rowHandle(room, first)) }
                }
            }
        }
    }

    private var panels: PanelArrangement { model.panels.arrangement }
    /// Grading needs height; it keeps its own share when stacked.
    private var stackedRatio: Binding<Double> { panels.isOpen(.colors) ? $colorRatio : $ratio }

    private func columnHandle(_ room: Double, _ left: Double) -> some View {
        Rectangle().fill(Surface.line).frame(width: Self.handle)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { value in
                    let start = dragStart ?? left
                    dragStart = start
                    let width = min(room - Self.sideMin, max(Self.sideMin, start + value.translation.width))
                    columnRatio = width / max(1, room)
                }
                .onEnded { _ in dragStart = nil })
            .onTapGesture(count: 2) { columnRatio = 0.5 }
            .help("Drag to resize panels; double-click to reset")
            .accessibilityLabel("Resize panels")
    }

    private func rowHandle(_ room: Double, _ top: Double) -> some View {
        Rectangle().fill(Surface.line).frame(height: Self.handle)
            .contentShape(Rectangle())
            .pointerStyle(.rowResize)
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { value in
                    let start = dragStart ?? top
                    dragStart = start
                    let height = EditorLayout.leftPanelHeight(available: room, ratio: (start + value.translation.height) / max(1, room))
                    stackedRatio.wrappedValue = height / max(1, room)
                }
                .onEnded { _ in dragStart = nil })
            .onTapGesture(count: 2) { stackedRatio.wrappedValue = panels.isOpen(.colors) ? 0.7 : 0.55 }
            .help("Drag to resize panels; double-click to reset")
            .accessibilityLabel("Resize panels")
    }
}

/// Gives the columns of the split view it lies in their widths again when `shape` changes. A split view keeps the widths it has, and
/// making a new one would throw away what is being written in the panels.
struct SplitWidths: NSViewRepresentable {
    let shape: Double
    let left: Double
    let preview: Double

    final class Marker: NSView { var shape: Double? }

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        defer { view.shape = shape }
        guard let old = view.shape, old != shape else { return }
        // After the columns have their new limits.
        DispatchQueue.main.async { [left, preview] in
            var above = view.superview
            while let now = above, (now as? NSSplitView)?.isVertical != true { above = now.superview }
            guard let split = above as? NSSplitView, split.arrangedSubviews.count > 2 else { return }
            // Twice: how far one can go depends on where the other is.
            for _ in 0..<2 {
                split.setPosition(left, ofDividerAt: 0)
                split.setPosition(left + split.dividerThickness + preview, ofDividerAt: 1)
            }
        }
    }
}
