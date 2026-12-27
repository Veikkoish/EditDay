import EditDayGraphics
import SwiftUI

/// The Font row of Text > Captions > Style: shows the current family and opens a searchable list of installed families
/// (a curated top section first). Choosing one calls `choose` once and closes the list.
struct FontPickerButton: View {
    let selected: String
    let choose: (String) -> Void
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 4) {
                Text(selected).font(.system(size: 12)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9))
            }
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Caption font, \(selected)")
        .popover(isPresented: $open, arrowEdge: .leading) {
            FontList(selected: selected) { name in open = false; if name != selected { choose(name) } }
        }
    }
}

private struct FontList: View {
    let selected: String
    let choose: (String) -> Void
    @State private var query = ""
    private let curated = CaptionFonts.installedCurated()
    private let all = CaptionFonts.installedFamilies()

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        let matches = q.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(q) }
        VStack(spacing: 0) {
            TextField("Search fonts", text: $query).textFieldStyle(.roundedBorder).padding(8)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if q.isEmpty {
                        header("Suggested")
                        ForEach(curated, id: \.self) { row($0) }
                        header("All fonts")
                    }
                    ForEach(matches, id: \.self) { row($0) }
                    if matches.isEmpty { Text("No fonts match").foregroundStyle(.secondary).padding(8) }
                }
            }
        }
        .frame(width: 240, height: 360)
    }

    private func header(_ title: String) -> some View {
        Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
    }

    private func row(_ name: String) -> some View {
        Button { choose(name) } label: {
            HStack {
                Text(name).font(Self.preview(name)).lineLimit(1)
                Spacer()
                if name == selected { Image(systemName: "checkmark").font(.system(size: 10)) }
            }
            .padding(.horizontal, 10).padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func preview(_ name: String) -> Font {
        name == CaptionFonts.systemRounded ? .system(size: 13, design: .rounded) : .custom(name, size: 13)
    }
}
