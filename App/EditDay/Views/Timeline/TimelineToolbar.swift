import EditDayCore
import SwiftUI

/// One icon button of the timeline toolbar: a 26x24 hit target with a hover and an "on" state.
struct ToolbarButton<Label: View>: View {
    let help: String
    var enabled = true
    var active = false
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var hovering = false

    static var hitSize: CGSize { CGSize(width: 26, height: 24) }

    var body: some View {
        Button(action: action) {
            label
                .frame(width: Self.hitSize.width, height: Self.hitSize.height)
                .foregroundStyle(active ? Color.white : (enabled ? Color.primary : Color.secondary.opacity(0.5)))
                .background(active ? AnyShapeStyle(Surface.accent)
                    : AnyShapeStyle(Color.primary.opacity(hovering && enabled ? 0.14 : 0)), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

extension ToolbarButton where Label == Image {
    init(_ systemImage: String, help: String, enabled: Bool = true, active: Bool = false, action: @escaping () -> Void) {
        self.init(help: help, enabled: enabled, active: active, action: action) { Image(systemName: systemImage) }
    }
}

/// Zoom slider drawn in plain SwiftUI (0 = whole video, 1 = most zoomed).
struct ZoomSlider: View {
    static let width: CGFloat = 110
    let value: Double
    let onChange: (Double) -> Void

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(0.14)).frame(height: 4)
            Capsule().fill(Surface.accent).frame(width: Self.width * value, height: 4)
            Circle().fill(Color.white).frame(width: 12, height: 12)
                .shadow(radius: 1)
                .offset(x: (Self.width - 12) * value)
        }
        .frame(width: Self.width, height: 24)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            onChange(min(1, max(0, (drag.location.x - 6) / (Self.width - 12))))
        })
        .help("Timeline zoom")
        .accessibilityLabel("Timeline zoom")
        .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(min(1, value + 0.1))
            case .decrement: onChange(max(0, value - 0.1))
            @unknown default: break
            }
        }
    }
}

/// The row above the timeline lanes: history, clip verbs, snap, zoom, readout, shortcut help.
struct TimelineToolbar: View {
    @Bindable var model: ProjectModel
    /// Fixed playhead time, for snapshots.
    var still: Double?
    @Environment(AppModel.self) private var app: AppModel?
    @State private var jumpPresented = false
    @State private var jumpFrame = 0

    static let height: CGFloat = 30

    var body: some View {
        let timeline = model.timeline
        let showMixer = Bindable(timeline).showMixer
        let hasSelection = timeline.selected != nil
        let canEdit = timeline.drag == nil && !model.content.map.entries.isEmpty
        HStack(spacing: 2) {
            ToolbarButton("slider.horizontal.3", help: "Audio mixer", active: showMixer.wrappedValue) { showMixer.wrappedValue.toggle() }
                .popover(isPresented: showMixer) { AudioMixer(model: model) }
            divider
            ToolbarButton("arrow.uturn.backward", help: tip(.undo, "Undo the last change, by you or the agent"),
                          enabled: model.historyState.canUndo) { model.undo() }
            ToolbarButton("arrow.uturn.forward", help: tip(.redo), enabled: model.historyState.canRedo) { model.redo() }
            divider
            ToolbarButton("scissors", help: tip(.split), enabled: canEdit) { timeline.split() }
            ToolbarButton("trash", help: tip(.delete), enabled: hasSelection && timeline.drag == nil) { timeline.deleteSelection() }
            ToolbarButton(help: tip(.trimStart), enabled: hasSelection && timeline.drag == nil) { timeline.trim(.start) } label: {
                Text("[").font(.system(size: 15, weight: .bold, design: .monospaced))
            }
            ToolbarButton(help: tip(.trimEnd), enabled: hasSelection && timeline.drag == nil) { timeline.trim(.end) } label: {
                Text("]").font(.system(size: 15, weight: .bold, design: .monospaced))
            }
            divider
            ToolbarButton(help: "Snap is \(timeline.snap ? "on" : "off") (N). Snaps drags to words, playhead and clip edges. Hold Option to bypass.",
                          active: timeline.snap) { timeline.snap.toggle() } label: { MagnetIcon() }
                .accessibilityValue(timeline.snap ? "On" : "Off")
            ToolbarButton("arrow.right.and.line.vertical.and.arrow.left",
                          help: timeline.pullsLater ? "Deleting or trimming a clip on V1 pulls everything later along, on all tracks. Click to leave a gap when trimming."
                              : "Trimming a clip on V1 leaves a gap and moves nothing else. Click to pull everything later along, on all tracks.",
                          active: timeline.pullsLater) { timeline.pullsLater.toggle() }
                .accessibilityIdentifier("pull-later")
                .accessibilityValue(timeline.pullsLater ? "On" : "Off")
            ToolbarButton("diamond.circle", help: "Keyframes on every clip are \(timeline.showAllKeyframes ? "shown" : "hidden"). Off shows them only on the selected clip.",
                          active: timeline.showAllKeyframes) { timeline.showAllKeyframes.toggle() }
                .accessibilityValue(timeline.showAllKeyframes ? "On" : "Off")
            divider
            ToolbarButton("minus.magnifyingglass", help: tip(.zoomOut)) { timeline.zoomStep(1 / 1.75) }
            ZoomSlider(value: timeline.zoomFraction) { timeline.setZoomFraction($0) }
            ToolbarButton("plus.magnifyingglass", help: tip(.zoomIn)) { timeline.zoomStep(1.75) }
            ToolbarButton(help: tip(.fit, "Show the whole video"), enabled: timeline.viewport != nil) { timeline.fit() } label: {
                Text("Fit").font(.system(size: 11, weight: .medium))
            }
            ToolbarButton("arrow.up.left.and.down.right.magnifyingglass", help: tip(.zoomSelection),
                          enabled: !timeline.selection.isEmpty) { timeline.zoomToSelection() }
            Spacer(minLength: 8)
            readout
            divider
            ToolbarButton("questionmark.circle", help: "Keyboard shortcuts (⌘/ or ?)") { app?.showShortcuts = true }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8).frame(height: Self.height)
    }

    private var divider: some View {
        Divider().frame(height: 14).padding(.horizontal, 4)
    }

    private func tip(_ action: ShortcutAction, _ detail: String? = nil) -> String {
        let item = Shortcuts.item(action)
        return "\(detail ?? item.title) (\(item.keys))"
    }

    @ViewBuilder private var readout: some View {
        let timeline = model.timeline
        let t = still ?? model.playback.time
        if let d = timeline.drag {
            Text(Self.hint(d, grid: timeline.frames)).font(.system(size: 11).monospacedDigit()).lineLimit(1)
                .minimumScaleFactor(0.8)
        } else {
            HStack(spacing: 8) {
                Text("\(TimeLabel.format(t)) / \(TimeLabel.format(model.content.duration))")
                    .foregroundStyle(.secondary).lineLimit(1)
                Button {
                    model.playback.pause()
                    jumpFrame = timeline.frames.frame(at: t)
                    jumpPresented = true
                } label: {
                    Text("F \(timeline.frames.frame(at: t))").fontWeight(.semibold)
                        .padding(.horizontal, 6).frame(minWidth: 52, minHeight: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Go to frame…")
                .popover(isPresented: $jumpPresented) {
                    let last = timeline.frames.lastFrame(duration: model.content.duration)
                    VStack(alignment: .leading) {
                        Text("Go to frame (0–\(last))").font(.headline)
                        TextField("Frame", value: $jumpFrame, format: .number.grouping(.never))
                            .onSubmit { timeline.seekFrame(jumpFrame); jumpPresented = false }
                        HStack {
                            Button("Cancel") { jumpPresented = false }.keyboardShortcut(.cancelAction)
                            Spacer()
                            Button("Go") { timeline.seekFrame(jumpFrame); jumpPresented = false }
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                    .buttonStyle(.bordered).frame(width: 205).padding()
                }
            }
            .font(.system(size: 11).monospacedDigit())
        }
    }

    static func hint(_ d: TimelineDrag, grid: FrameGrid) -> String {
        let start = grid.frame(at: d.proposed.lowerBound)
        let end = grid.frame(at: d.proposed.upperBound)
        let delta = d.edge == .end ? end - grid.frame(at: d.original.upperBound) : start - grid.frame(at: d.original.lowerBound)
        let lane = !d.group.isEmpty ? "\(d.group.count) items · "
            : d.edge == nil ? "\(TimelineModel.laneName(d.lane)) · " : ""
        return lane + "F \(start) – \(end)   ·   \(end - start) frames   ·   " +
            String(format: "%+d", delta) + (d.snapped ? "  snapped" : "")
    }
}
