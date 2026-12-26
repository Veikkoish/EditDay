import EditDayCore
import EditDayInboxKit
import EditDayPipeline
import SwiftUI

/// "Media from Phone…": connect the server, see what was sent, put it in its projects.
struct InboxSheet: View {
    @Bindable var inbox: InboxModel
    /// Where media can go when the phone's project is gone.
    var projects: [ProjectListing] = []
    var still = false
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var code = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Media from Phone").font(.headline)
                Text(inbox.host.map { "Through \($0)" } ?? "Photos and videos you send from your phone, through your own server.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if inbox.connected { list } else { connect }
            if let problem = inbox.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else if let notice = inbox.notice {
                Label(notice, systemImage: "checkmark.circle").font(.callout).foregroundStyle(.secondary)
            }
            buttons
        }
        .padding(16).frame(width: 480)
        .task { if !still { await inbox.check() } }
        .uiTestID("inbox-sheet")
    }

    private var connect: some View {
        VStack(alignment: .leading, spacing: 8) {
            field("Address", "https://…", $address)
            field("Code", "XXXXX-XXXXX", $code)
            Text("The server shows a code with `pair mac`. It works once, for ten minutes.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func field(_ title: String, _ hint: String, _ text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.callout).frame(width: 64, alignment: .leading)
            if still { Text(hint).font(.callout).foregroundStyle(.secondary) } else {
                TextField(title, text: text, prompt: Text(hint)).textFieldStyle(.roundedBorder).labelsHidden().onSubmit(join)
            }
        }
    }

    private func join() { inbox.connect(address: address, code: code); code = "" }

    @ViewBuilder private var list: some View {
        if let now = inbox.fetching {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(now.name).font(.callout).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(now.done, format: .percent.precision(.fractionLength(0))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if !still { ProgressView(value: min(1, now.done)) }
            }
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        } else if inbox.entries.isEmpty {
            Text(inbox.checking ? "Looking for new media" : "Nothing new.").font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        } else if still {
            VStack(spacing: 8) { rows }.frame(minHeight: 120, alignment: .top)
        } else {
            ScrollView { LazyVStack(spacing: 8) { rows } }.frame(minHeight: 120, maxHeight: 320)
        }
    }

    private var rows: some View {
        ForEach(inbox.entries) { entry in
            HStack(spacing: 8) {
                Image(systemName: symbol(entry)).foregroundStyle(.secondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.name).font(.callout).lineLimit(1).truncationMode(.middle)
                    Text(entry.problem ?? place(entry)).font(.caption)
                        .foregroundStyle(entry.problem != nil || entry.place == .gone ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).lineLimit(2)
                }
                Spacer(minLength: 8)
                Text(Int64(entry.size), format: .byteCount(style: .file)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if entry.place == .gone, !still {
                    Menu("Choose…") {
                        ForEach(projects.prefix(30)) { project in
                            Button(project.title) { inbox.fetch(entry, into: URL(fileURLWithPath: project.path, isDirectory: true)) }
                        }
                    }
                    .fixedSize().help("The project this was sent to is not on this Mac. Choose another one.")
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func symbol(_ entry: InboxEntry) -> String {
        switch entry.kind { case .photo: "photo"; case .video: "film"; case .audio: "waveform" }
    }

    private func place(_ entry: InboxEntry) -> String {
        switch entry.place {
        case .project(let title): title
        case .new(let title): "New project: \(title)"
        case .gone: "Its project is not on this Mac"
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if inbox.connected {
                Button("Disconnect") { inbox.disconnect() }.disabled(inbox.fetching != nil).help("Forget the server on this Mac")
            }
            Spacer()
            Button(inbox.fetching == nil ? "Close" : "Hide") { dismiss() }.keyboardShortcut(.cancelAction)
            if inbox.fetching != nil {
                Button("Stop") { inbox.stop() }.help("What has arrived is kept for the next time")
            } else if inbox.connected {
                Button("Add to Projects") { inbox.fetch() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!inbox.entries.contains { $0.place != .gone })
            } else {
                Button(inbox.connecting ? "Connecting" : "Connect", action: join).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(inbox.connecting || !still && (address.isEmpty || code.isEmpty))
            }
        }
    }
}
