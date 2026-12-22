import AppKit
import EditDayCore
import SwiftUI

/// Marks on a picture: an Add menu and one row each. The selected row opens its settings.
struct HighlightList: View {
    let context: CameraContext
    let marks: [PictureHighlight]
    @Binding var selected: String?
    var still = false
    let add: (PictureHighlight.Shape) -> Void
    /// Changes a draft of the mark, from how it was when the gesture began.
    let change: (String, (PictureHighlight) -> PictureHighlight) -> Void
    let commit: () -> Void
    let delete: (String) -> Void
    let setColor: (String, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Highlights").font(.headline)
                Spacer()
                if still {
                    Label("Add", systemImage: "plus").font(.callout)
                } else {
                    Menu {
                        ForEach(PictureHighlight.Shape.allCases, id: \.self) { shape in
                            Button { add(shape) } label: { Label(shape.title, systemImage: Self.symbol(shape)) }
                        }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Draw a mark on the picture, starting at the playhead")
                    .accessibilityLabel("Add highlight")
                }
            }
            if marks.isEmpty {
                Text("Circle or underline a part of the picture.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(marks) { mark in
                HighlightRow(context: context, mark: mark, isOpen: mark.id == selected, still: still,
                             toggle: { selected = selected == mark.id ? nil : mark.id },
                             change: { change(mark.id, $0) }, commit: commit, delete: { delete(mark.id) },
                             setColor: { setColor(mark.id, $0) })
            }
        }
    }

    static func symbol(_ shape: PictureHighlight.Shape) -> String {
        switch shape {
        case .ellipse: "circle"
        case .box: "rectangle"
        case .underline: "underline"
        case .spotlight: "flashlight.on.fill"
        }
    }
}

private struct HighlightRow: View {
    let context: CameraContext
    let mark: PictureHighlight
    let isOpen: Bool
    let still: Bool
    let toggle: () -> Void
    let change: ((PictureHighlight) -> PictureHighlight) -> Void
    let commit: () -> Void
    let delete: () -> Void
    let setColor: (String) -> Void
    @State private var hovering = false
    @State private var picked: Color?
    @State private var pending: Task<Void, Never>?

    private static let swatches = [("Orange", "#FF9F0A"), ("Red", "#FF3B30"), ("Yellow", "#FFD60A"), ("Blue", "#0A84FF"), ("White", "#FFFFFF")]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if isOpen { settings }
        }
        .padding(8)
        .background(isOpen ? Surface.accent.opacity(0.15) : Color.primary.opacity(hovering ? 0.08 : 0),
                    in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
        .animation(.easeInOut(duration: 0.15), value: hovering)
        .onDisappear { pending?.cancel() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Image(systemName: HighlightList.symbol(mark.shape)).font(.callout)
                        .foregroundStyle(mark.shape == .spotlight ? .primary : mark.swiftUIColor).frame(width: 16)
                    Text(mark.shape.title).font(.callout)
                    Spacer(minLength: 4)
                    Text("\(output(mark.start)) – \(mark.end.map(output) ?? "end")")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(mark.shape.title) highlight")
            .accessibilityValue(isOpen ? "open" : "closed")
            Button(role: .destructive, action: delete) {
                Image(systemName: "trash").font(.callout).foregroundStyle(.secondary).frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Delete highlight").accessibilityLabel("Delete highlight")
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 8) {
            // A spotlight only dims what is around it: it has no line.
            if mark.shape != .spotlight {
                colors
                InspectorSlider(title: "Width", value: mark.width * 100, range: 0.2...4, text: String(format: "%.1f%%", mark.width * 100),
                                still: still, change: { v in change { var m = $0; m.width = v / 100; return m } }, end: commit)
            }
            InspectorSlider(title: mark.shape == .spotlight ? "Fade in" : "Draw", value: mark.draw, range: 0...3,
                            text: String(format: "%.1f s", mark.draw), still: still,
                            change: { v in change { var m = $0; m.draw = v; return m } }, end: commit)
            time("Start", output(mark.start), enabled: canStart, help: "Start at the playhead") {
                guard let now = context.localTime else { return }
                change { var m = $0; m.start = now; return m }
                commit()
            }
            HStack(spacing: 8) {
                time("End", mark.end.map(output) ?? "Clip end", enabled: canEnd, help: "End at the playhead") {
                    guard let now = context.localTime else { return }
                    change { var m = $0; m.end = now; return m }
                    commit()
                }
                if mark.end != nil {
                    Button {
                        change { var m = $0; m.end = nil; return m }
                        commit()
                    } label: { Image(systemName: "arrow.right.to.line") }
                    .buttonStyle(.borderless).help("Keep to the end of the clip").accessibilityLabel("Keep to the end of the clip")
                }
            }
        }
    }

    private var colors: some View {
        HStack(spacing: 8) {
            Text("Color").font(.caption).frame(width: 48, alignment: .leading)
            ForEach(Self.swatches, id: \.1) { swatch($0.0, $0.1) }
            if !still {
                ColorPicker("Other color", selection: Binding(get: { picked ?? mark.swiftUIColor }, set: { pick($0) }), supportsOpacity: false)
                    .labelsHidden().controlSize(.small).help("Other color…").accessibilityLabel("Other color")
            }
        }
    }

    private func swatch(_ name: String, _ hex: String) -> some View {
        let current = mark.color.uppercased() == hex
        var sample = mark
        sample.color = hex
        return Button { setColor(hex) } label: {
            Circle().fill(sample.swiftUIColor).frame(width: 16, height: 16)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
                .padding(4)
                .overlay(Circle().strokeBorder(current ? Color.primary : .clear, lineWidth: 1.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain).help(name).accessibilityLabel(name)
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    /// The system picker reports every step and never says when it is done, so the edit waits for a short rest.
    private func pick(_ color: Color) {
        picked = color
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            func byte(_ v: CGFloat) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
            setColor(String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent)))
            picked = nil
        }
    }

    private func time(_ title: String, _ value: String, enabled: Bool, help: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.caption).frame(width: 48, alignment: .leading)
            Text(value).font(.caption.monospacedDigit())
            Spacer(minLength: 4)
            Button("Here", action: action).buttonStyle(.bordered).controlSize(.small).disabled(!enabled)
                .help(help).accessibilityLabel(help)
        }
    }

    private var canStart: Bool { context.localTime.map { now in mark.end.map { now < $0 } ?? true } ?? false }
    private var canEnd: Bool { context.localTime.map { $0 > mark.start } ?? false }

    private func output(_ local: Double) -> String { TimeLabel.format(context.editing.outputTime(local)) }
}
