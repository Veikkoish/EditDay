import AppKit
import SwiftUI

/// Persistent, non-blocking errors: the user can keep working, inspect, copy, or dismiss.
struct ErrorToast: View {
    let message: String
    let dismiss: () -> Void
    @State private var details = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Label("Something needs attention", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                Spacer()
                Button(action: dismiss) { Image(systemName: "xmark") }.buttonStyle(.plain).help("Dismiss")
            }
            Text(message.components(separatedBy: .newlines).first ?? message)
                .font(.callout).lineLimit(details ? nil : 2)
            if details {
                ScrollView { Text(message).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 140)
            }
            HStack {
                Button(details ? "Hide Details" : "Details") { details.toggle() }
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("EditDay · \(Date().ISO8601Format())\n\(message)", forType: .string)
                }
            }
            .controlSize(.small)
        }
        .padding(14).frame(width: 350)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.orange.opacity(0.5)))
        .shadow(radius: 12)
        .onChange(of: message) { _, _ in details = false }
    }
}
