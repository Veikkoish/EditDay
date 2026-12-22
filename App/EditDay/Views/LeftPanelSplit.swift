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
            if let one = panels.open.first, panels.open.count == 1 {
                WorkPanel(panel: one, model: model, scrollable: scrollable)
            } else if geo.size.width >= 2 * Self.sideMin + Self.handle { sideBySide(geo.size) } else { stacked(geo.size) }
        }
    }

    private var panels: PanelArrangement { model.panels.arrangement }
    /// Grading needs height; it keeps its own share when stacked.
    private var stackedRatio: Binding<Double> { panels.isOpen(.colors) ? $colorRatio : $ratio }

    @ViewBuilder private func slot(_ slot: PanelArrangement.Slot) -> some View {
        if let panel = panels.panel(in: slot) { WorkPanel(panel: panel, model: model, scrollable: scrollable).id(panel) }
    }
    private var upper: some View { slot(.leading) }
    private var lower: some View { slot(.trailing) }

    private func sideBySide(_ size: CGSize) -> some View {
        let room = max(0, size.width - Self.handle)
        let left = min(room - Self.sideMin, max(Self.sideMin, room * columnRatio))
        return HStack(spacing: 0) {
            upper.frame(width: left)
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
            lower.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func stacked(_ size: CGSize) -> some View {
        let room = max(0, size.height - 6)
        let top = EditorLayout.leftPanelHeight(available: room, ratio: stackedRatio.wrappedValue)
        return VStack(spacing: 0) {
            upper.frame(height: top)
            Rectangle().fill(Surface.line).frame(height: 6)
                .contentShape(Rectangle())
                .pointerStyle(.rowResize)
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let start = dragStart ?? top
                        dragStart = start
                        let height = EditorLayout.leftPanelHeight(available: room,
                                                                 ratio: (start + value.translation.height) / max(1, room))
                        stackedRatio.wrappedValue = height / max(1, room)
                    }
                    .onEnded { _ in dragStart = nil })
                .onTapGesture(count: 2) { stackedRatio.wrappedValue = panels.isOpen(.colors) ? 0.7 : 0.55 }
                .help("Drag to resize panels; double-click to reset")
                .accessibilityLabel("Resize panels")
            lower.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
