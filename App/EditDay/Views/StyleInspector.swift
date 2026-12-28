import EditDayCore
import EditDayGraphics
import EditDayPipeline
import SwiftUI

/// Text > Captions > Style: how the captions look. One click on a preset swatch restyles every caption; the controls
/// below fine-tune the project's look. Every change is one strict edit (`ProjectModel.setCaptionStyle`).
struct StyleInspector: View {
    @Bindable var model: ProjectModel
    /// Snapshot mode: no ScrollView (ImageRenderer draws none).
    var still = false
    @State private var savedDefault = false

    var body: some View {
        if still {
            Color.clear.overlay(alignment: .top) { content }.clipped()
        } else {
            ScrollView { content }.uiTestID("caption-style")
        }
    }

    private static let textColors = ["#FFFFFF", "#FFE600", "#FF9F0A", "#FF4D8D", "#3DD6FF", "#4CD964", "#000000"]

    private var content: some View {
        let style = model.content.inputs.style
        let current = model.content.inputs.project.style
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("PRESETS").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if model.pendingWordEdits > 0 { ProgressView().controlSize(.small).accessibilityLabel("Updating captions") }
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(StyleLoader.presets) { preset in
                    PresetSwatch(preset: preset, selected: preset.id == current) {
                        model.setCaptionStyle(CaptionStyleEdit(preset: preset.id))
                    }
                }
            }
            Divider().padding(.vertical, 2)
            Text("CAPTIONS").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack {
                Text("Font").font(.system(size: 12))
                Spacer(minLength: 8)
                FontPickerButton(selected: style.font) { model.setCaptionStyle(CaptionStyleEdit(font: $0)) }
            }
            ValueStepper(title: "Size", value: style.size, range: 0.02...0.10, step: 0.002,
                         format: { $0.formatted(.percent.precision(.fractionLength(1))) },
                         onChange: { model.setCaptionStyle(CaptionStyleEdit(size: $0)) })
            ValueStepper(title: "Height", value: style.centerY, range: 0.1...0.9, step: 0.025,
                         format: { $0.formatted(.percent.precision(.fractionLength(1))) },
                         onChange: { model.setCaptionStyle(CaptionStyleEdit(centerY: $0)) })
            ColorRow(title: "Text", colors: Self.textColors, selected: style.color) {
                model.setCaptionStyle(CaptionStyleEdit(color: $0))
            }
            ColorRow(title: "Outline", colors: Self.textColors, selected: style.outlineColor) {
                model.setCaptionStyle(CaptionStyleEdit(outlineColor: $0))
            }
            ValueStepper(title: "Outline width", value: style.outlineWidth, range: 0...0.3, step: 0.02,
                         format: { $0.formatted(.percent.precision(.fractionLength(0))) },
                         onChange: { model.setCaptionStyle(CaptionStyleEdit(outlineWidth: $0)) })
            Button { model.setCaptionStyle(CaptionStyleEdit(box: !style.box)) } label: {
                HStack {
                    Text("Background box").font(.system(size: 12))
                    Spacer()
                    Image(systemName: style.box ? "checkmark.square.fill" : "square")
                        .font(.system(size: 15)).foregroundStyle(style.box ? Surface.accent : .secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Background box, \(style.box ? "on" : "off")")
            Divider().padding(.vertical, 2)
            CaptionMotionSettings(model: model, style: style, colors: Self.textColors, still: still)
            Divider().padding(.vertical, 2)
            Button("Save as Default") {
                // New projects start as 9:16, where this height is another.
                let zones = model.content.inputs.zones
                var style = style
                style.centerY = zones.vertical.height(style.centerY, from: zones)
                let value = CaptionDefault(preset: current, style: style)
                if let data = try? JSONEncoder().encode(value) {
                    UserDefaults.standard.set(data, forKey: "customCaptionDefault")
                    UserDefaults.standard.set(current, forKey: "defaultCaptionStyle")
                    savedDefault = true
                }
            }
            .help("Use this caption style for new projects")
            if savedDefault { Text("Default saved").font(.caption).foregroundStyle(.secondary) }
            Text("Applies to every caption in the project. Choosing a preset resets these, but keeps the keywords.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// One preset tile: the style's own look rendered by `CaptionRasterizer`, its name, and a ring when current.
private struct PresetSwatch: View {
    let preset: StyleLoader.Preset
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Group {
                    if preset.isAnimated { CaptionTile(style: preset.style, height: 40, text: "Say it now", keyword: preset.style.highlight == nil ? 1 : nil) } else {
                        // The sample is an overlay at natural size: it is cropped by the fixed-size tile and never sizes it.
                        LinearGradient(colors: [Color(white: 0.34), Color(white: 0.16)], startPoint: .top, endPoint: .bottom)
                            .frame(maxWidth: .infinity).frame(height: 40)
                            .overlay {
                                Image(decorative: CaptionFonts.swatch(style: preset.style, text: "Caption", side: 280), scale: 2)
                                    .fixedSize()
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Surface.accent : Color.white.opacity(0.12),
                                                                          lineWidth: selected ? 2 : 1))
                Text(preset.name).font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.secondary).lineLimit(1)
            }
            // The sample is bigger than the tile: without this the hit area covers the tiles around it.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(preset.name) caption style\(selected ? ", current" : "")")
    }
}

struct ColorRow: View {
    let title: String
    let colors: [String]
    let selected: String
    let pick: (String) -> Void

    var body: some View {
        HStack(spacing: 5) {
            Text(title).font(.system(size: 12))
            Spacer(minLength: 8)
            ForEach(colors, id: \.self) { hex in
                let on = hex.caseInsensitiveCompare(selected) == .orderedSame
                Button { pick(hex) } label: {
                    Circle().fill(Color(hex: hex)).frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1))
                        .padding(2)
                        .overlay(Circle().strokeBorder(on ? Surface.accent : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(title) \(hex)\(on ? ", current" : "")")
            }
        }
    }
}

private extension Color {
    init(hex: String) {
        let v = UInt64(hex.dropFirst(), radix: 16) ?? 0xFFFFFF
        self.init(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255, opacity: 1)
    }
}
