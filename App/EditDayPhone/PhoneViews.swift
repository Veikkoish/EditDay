import EditDayInboxKit
import PhotosUI
import SwiftUI

struct PhoneView: View {
    @Bindable var model: PhoneModel

    var body: some View {
        NavigationStack {
            if model.connected { MediaView(model: model) } else { ConnectView(model: model) }
        }
        .tint(Color(red: 0.88, green: 0.54, blue: 0.37))
    }
}

/// The server's address and a code from it, once.
private struct ConnectView: View {
    let model: PhoneModel
    @State private var address = ""
    @State private var code = ""

    var body: some View {
        Form {
            Section {
                TextField("Address, https://…", text: $address).keyboardType(.URL).textContentType(.URL)
                TextField("Code", text: $code).font(.body.monospaced())
            } footer: {
                Text("Your server shows a code with “pair phone”. It works once, for ten minutes.")
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            if let problem = model.problem { Text(problem).foregroundStyle(.orange) }
            Button(model.connecting ? "Connecting" : "Connect") { model.connect(address: address, code: code) }
                .disabled(model.connecting || address.isEmpty || code.isEmpty)
            if !model.new.isEmpty { Text("\(model.new.count) shared files wait here until you are connected.").foregroundStyle(.secondary) }
        }
        .navigationTitle("Connect to EditDay")
    }
}

private struct MediaView: View {
    let model: PhoneModel
    @State private var picked: [PhotosPickerItem] = []
    @State private var choosing = false

    var body: some View {
        List {
            if let problem = model.problem { Section { Text(problem).font(.callout).foregroundStyle(.orange) } }
            if !model.new.isEmpty {
                Section("New") {
                    ForEach(model.new) { JobRow(job: $0, model: model) }
                    Button("Choose Project") { choosing = true }.fontWeight(.semibold)
                }
            }
            if !model.sending.isEmpty { Section("Sending") { ForEach(model.sending) { JobRow(job: $0, model: model) } } }
            if !model.sent.isEmpty {
                Section("Sent") {
                    ForEach(model.sent) { JobRow(job: $0, model: model) }
                    Button("Clear List") { model.clearSent() }.font(.callout)
                }
            }
            if model.jobs.isEmpty, model.copying == 0 {
                Text("Share photos and videos to EditDay from Photos, or add them here.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("EditDay")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if model.copying > 0 { ProgressView().accessibilityLabel("Copying \(model.copying)") } else {
                    // `.current` keeps the original quality.
                    PhotosPicker(selection: $picked, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
                        Label("Add", systemImage: "plus")
                    }
                }
            }
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Text(model.host ?? "")
                    Button("Disconnect", role: .destructive) { model.disconnect() }
                } label: { Label("Server", systemImage: "server.rack") }
            }
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            model.add(items)
            picked = []
        }
        .refreshable { model.refresh() }
        .sheet(isPresented: $choosing) { ProjectPicker(model: model) }
        #if DEBUG
        .task { if PhoneDebug.showsProjects { choosing = true } }
        #endif
    }
}

private struct JobRow: View {
    let job: InboxJob
    let model: PhoneModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: job.kind == .photo ? "photo" : job.kind == .video ? "film" : "waveform").foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.name).lineLimit(1).truncationMode(.middle)
                if job.state == .sending, job.problem == nil { ProgressView(value: job.done) }
                Text(detail).font(.caption).foregroundStyle(job.problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                if job.problem == InboxError.unknownProject.message {
                    Button("Choose Another Project") { model.chooseAgain(job) }.buttonStyle(.borderless).font(.callout)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if job.state == .sent { Image(systemName: "checkmark").foregroundStyle(.secondary).accessibilityLabel("Sent") }
        }
        .accessibilityElement(children: .contain)
        .swipeActions {
            Button(job.state == .sending ? "Stop" : "Remove", role: .destructive) { model.remove(job) }
        }
    }

    private var detail: String {
        if let problem = job.problem { return problem }
        let size = Int64(job.size).formatted(.byteCount(style: .file))
        return switch job.state {
        case .new: size
        case .sending: "\(size) to \(job.project?.title ?? "")"
        case .sent: "Received for \(job.project?.title ?? "")"
        }
    }
}

struct ProjectPicker: View {
    let model: PhoneModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""

    var body: some View {
        NavigationStack {
            List {
                Section("New Project") {
                    HStack {
                        TextField("Name", text: $title).onSubmit(make)
                        Button("Create", action: make).disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    ForEach(model.projects.wanted) { project in Button(project.title) { choose(project, wanted: true) }.foregroundStyle(.primary) }
                }
                Section("On the Mac") {
                    ForEach(model.projects.projects) { project in Button(project.title) { choose(project, wanted: false) }.foregroundStyle(.primary) }
                    if model.projects.projects.isEmpty { Text("The Mac has not sent its projects yet.").foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Send to").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func make() {
        let name = title.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        choose(InboxProject(id: UUID().uuidString.lowercased(), title: String(name.prefix(60))), wanted: true)
    }

    private func choose(_ project: InboxProject, wanted: Bool) {
        model.send(to: project, wanted: wanted)
        dismiss()
    }
}
