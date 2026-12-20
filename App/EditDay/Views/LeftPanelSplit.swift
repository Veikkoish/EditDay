import EditDayCore
import SwiftUI

/// Transcript/captions/text next to media/audio when the column is wide enough for both, stacked otherwise.
struct LeftPanelSplit: View {
    let model: ProjectModel
    var scrollable = true
    @AppStorage("leftPanelSplitRatio") private var ratio = 0.55
    @AppStorage("leftPanelColumnRatio") private var columnRatio = 0.5
    @State private var dragStart: Double?

    /// Each panel needs this much width to stay usable side by side.
    private static let sideMin = 280.0, handle = 6.0

    var body: some View {
        GeometryReader { geo in
            if geo.size.width >= 2 * Self.sideMin + Self.handle { sideBySide(geo.size) } else { stacked(geo.size) }
        }
    }

    private var upper: some View { BottomPanel(model: model, scrollable: scrollable, tabs: [.transcript, .captions, .text]) }
    private var lower: some View {
        BottomPanel(model: model, scrollable: scrollable, tabs: [.media, .audio], usesMediaTab: true)
    }

    private func sideBySide(_ size: CGSize) -> some View {
        let room = max(0, size.width - Self.handle)
        let left = min(room - Self.sideMin, max(Self.sideMin, room * columnRatio))
        return HStack(spacing: 0) {
            upper.frame(width: left)
            Rectangle().fill(Color.white.opacity(0.10)).frame(width: Self.handle)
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
                .accessibilityLabel("Resize transcript and media panels")
            lower.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func stacked(_ size: CGSize) -> some View {
        let room = max(0, size.height - 6)
        let top = EditorLayout.leftPanelHeight(available: room, ratio: ratio)
        return VStack(spacing: 0) {
            upper.frame(height: top)
            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 6)
                .contentShape(Rectangle())
                .pointerStyle(.rowResize)
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let start = dragStart ?? top
                        dragStart = start
                        let height = EditorLayout.leftPanelHeight(available: room,
                                                                 ratio: (start + value.translation.height) / max(1, room))
                        ratio = height / max(1, room)
                    }
                    .onEnded { _ in dragStart = nil })
                .onTapGesture(count: 2) { ratio = 0.55 }
                .help("Drag to resize panels; double-click to reset")
                .accessibilityLabel("Resize transcript and media panels")
            lower.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
