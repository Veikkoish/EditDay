import SwiftUI

/// Segmented control drawn in pure SwiftUI (AppKit-backed pickers don't render in `ImageRenderer`).
struct SegmentedBar<Option: Identifiable & Equatable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    /// A tooltip for each option.
    var help: ((Option) -> String)?
    var horizontalPadding: CGFloat = 11

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                Button {
                    selection = option
                } label: {
                    Text(label(option)).lineLimit(1).fixedSize()
                        .font(.system(size: 12, weight: option == selection ? .semibold : .regular))
                        .padding(.horizontal, horizontalPadding)
                        .padding(.vertical, 5)
                        .background(option == selection ? AnyShapeStyle(Surface.accent.opacity(0.22))
                            : AnyShapeStyle(Color.clear), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .modifier(OptionalHelp(text: help?(option)))
                .accessibilityAddTraits(option == selection ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.quaternary.opacity(0.6), in: Capsule())
    }
}

/// A tooltip only where there is one; an empty one would hide the tooltip of the view around it.
private struct OptionalHelp: ViewModifier {
    let text: String?
    func body(content: Content) -> some View { if let text { content.help(text) } else { content } }
}

struct PillToggle: View {
    let label: String
    let systemImage: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Label(label, systemImage: systemImage)
                .font(.system(size: 12, weight: isOn ? .semibold : .regular))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(isOn ? AnyShapeStyle(Surface.accent.opacity(0.22))
                    : AnyShapeStyle(.quaternary.opacity(0.6)), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Label, value and − / + buttons (26x24 hit targets). Pure SwiftUI, so it also draws in snapshots.
struct ValueStepper: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String
    let onChange: (Double) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(title).font(.system(size: 12))
            Spacer(minLength: 8)
            ToolbarButton("minus", help: "Decrease \(title.lowercased())", enabled: value > range.lowerBound + 1e-9) {
                onChange(max(range.lowerBound, value - step))
            }
            Text(format(value)).font(.system(size: 12).monospacedDigit())
                .frame(minWidth: 46)
            ToolbarButton("plus", help: "Increase \(title.lowercased())", enabled: value < range.upperBound - 1e-9) {
                onChange(min(range.upperBound, value + step))
            }
        }
    }
}
