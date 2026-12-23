import SwiftUI

/// Cheat sheet of every keyboard action, generated from `Shortcuts.all`. Opens with ⌘/ or ?.
struct ShortcutSheet: View {
    var onClose: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Keyboard Shortcuts").font(.title3.weight(.semibold))
                Spacer()
                Button("Done", action: onClose).keyboardShortcut(.cancelAction)
            }
            HStack(alignment: .top, spacing: 36) {
                column([.playback, .timeline])
                column([.editing, .general])
            }
            Text("Single keys work while the timeline has focus, not while you type in a text field.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(22)
        .frame(width: 640)
    }

    private func column(_ groups: [ShortcutGroup]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(groups, id: \.self) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.rawValue.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(Shortcuts.items(in: group)) { item in
                        HStack(spacing: 10) {
                            Text(item.title).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(item.keys).font(.system(.callout, design: .monospaced))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
