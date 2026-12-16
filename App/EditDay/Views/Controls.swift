import SwiftUI

/// Segmented control drawn in pure SwiftUI (AppKit-backed pickers don't render in `ImageRenderer`).
struct SegmentedBar<Option: Identifiable & Equatable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                Button {
                    selection = option
                } label: {
                    Text(label(option))
                        .font(.system(size: 12, weight: option == selection ? .semibold : .regular))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(option == selection ? AnyShapeStyle(Color.accentColor.opacity(0.22))
                            : AnyShapeStyle(Color.clear), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(.quaternary.opacity(0.6), in: Capsule())
    }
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
                .background(isOn ? AnyShapeStyle(Color.accentColor.opacity(0.22))
                    : AnyShapeStyle(.quaternary.opacity(0.6)), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
