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
    @State var showsDevices = false
    /// The server a pasted line leads to, until the user has agreed.
    @State private var asking: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Media from Phone").font(.headline)
                Text(inbox.host.map { "Through \($0)" } ?? "Photos and videos you send from your phone, through your own server.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if inbox.connected {
                list
                if !inbox.coming.isEmpty { coming }
                if let bad = inbox.problemsWithServer { Label(bad, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
                Divider()
                if still { Label("Add to projects by itself", systemImage: "checkmark.square").font(.callout) } else {
                    Toggle("Add to projects by itself", isOn: $inbox.automatic).font(.callout)
                        .help("New projects and media from the phone appear without a click while EditDay is open")
                }
                DisclosureGroup("Devices", isExpanded: $showsDevices) { InboxDevices(inbox: inbox) }.font(.callout)
            } else { connect }
            if let problem = inbox.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else if let notice = inbox.notice {
                Label(notice, systemImage: "checkmark.circle").font(.callout).foregroundStyle(.secondary)
            }
            buttons
        }
        .padding(16).frame(width: 480)
        .task {
            guard !still else { return }
            await inbox.check()
            await inbox.loadServer()
        }
        .confirmationDialog("Connect to \(asking ?? "")?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } })) {
            Button("Connect") { connectNow() }
        } message: { Text("Only if this is your own server. Media from it comes to this Mac, and it hears the names of your projects.") }
        .uiTestID("inbox-sheet")
    }

    private var connect: some View {
        VStack(alignment: .leading, spacing: 8) {
            field("Line", "EditDay mac https://… XXXXX-XXXXX", $address)
            Text("Run `editday-inbox pair mac` on the server and paste the line it shows. It works once, for ten minutes.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // Only an address was typed: then the code is on its own.
            if needsCode { field("Code", "XXXXX-XXXXX", $code) }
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

    private var needsCode: Bool { !address.isEmpty && !address.trimmingCharacters(in: .whitespaces).contains(" ") }

    private var coming: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(inbox.coming) { some in
                Label("\(some.title): \(some.words)", systemImage: "iphone.and.arrow.forward").lineLimit(2)
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func join() {
        guard !inbox.connecting, !address.isEmpty, !needsCode || !code.isEmpty else { return }
        // What is no address goes on too, only to hear why not.
        if let host = Inbox.host(in: address) { asking = host } else { connectNow() }
    }

    private func connectNow() { inbox.connect(address: address, code: code); code = "" }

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
                Button("Disconnect") { inbox.disconnect() }.disabled(inbox.fetching != nil).help("Sign this Mac out of the server")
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
                    .disabled(inbox.connecting || !still && (address.isEmpty || needsCode && code.isEmpty))
            }
        }
    }
}

/// Who the server lets in. Removing one works at once, also for a phone that is lost.
private struct InboxDevices: View {
    let inbox: InboxModel
    @State private var removing: InboxDevice?

    var body: some View {
        VStack(spacing: 8) {
            ForEach(inbox.devices) { device in
                HStack(spacing: 8) {
                    Image(systemName: device.role == "phone" ? "iphone" : "laptopcomputer").foregroundStyle(.secondary).frame(width: 24)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(device.name).lineLimit(1)
                        Text(device.you ? "This Mac" : seen(device)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if !device.you { Button("Remove…") { removing = device } }
                }
            }
            if inbox.devices.isEmpty { Text("The list is not here yet.").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .padding(.top, 8)
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { device in
            Button("Remove", role: .destructive) { inbox.revoke(device) }
        } message: { _ in Text("It loses its access at once. To use it again, pair it again on the server.") }
    }

    private func seen(_ device: InboxDevice) -> String {
        guard let seen = device.seen else { return "Never used" }
        return "Last seen \(Date(timeIntervalSince1970: seen).formatted(date: .abbreviated, time: .shortened))"
    }
}

extension InboxModel {
    /// What the owner of the server should hear about, though nothing is broken yet.
    var problemsWithServer: String? {
        guard let status else { return nil }
        if status.free < 20_000_000_000 { return "The server has room for only \(Int64(status.free).formatted(.byteCount(style: .file))) more." }
        guard let backup = status.backup else { return "The server has never made a backup." }
        let days = Int(Date().timeIntervalSince1970 - backup) / 86400
        return days >= 3 ? "The server’s last backup was \(days) days ago." : nil
    }
}
