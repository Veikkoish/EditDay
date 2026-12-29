import EditDayInboxKit
import PhotosUI
import SwiftUI

struct PhoneView: View {
    @Bindable var model: PhoneModel

    var body: some View {
        NavigationStack {
            if model.connected { MediaView(model: model) } else { PhoneConnectView(model: model) }
        }
        .tint(Color("AccentColor"))
    }
}

private struct MediaView: View {
    @Bindable var model: PhoneModel
    @State private var picked: [PhotosPickerItem] = []
    @State private var choosing = false
    @State private var settings = false
    @State private var pairing = false

    var body: some View {
        List {
            trouble
            if !model.new.isEmpty || model.copying > 0 {
                Section("New") {
                    ForEach(model.new) { JobRow(job: $0, model: model) }
                    if model.copying > 0 {
                        HStack(spacing: 12) {
                            ProgressView().frame(width: 40)
                            Text("Copying \(model.copying == 1 ? "1 file" : "\(model.copying) files") from Photos").foregroundStyle(.secondary)
                        }
                    }
                    Button("Choose Project") { choosing = true }.fontWeight(.semibold)
                }
            }
            ForEach(model.groups) { GroupSection(group: $0, model: model) }
        }
        .overlay {
            if model.jobs.isEmpty, model.copying == 0 {
                ContentUnavailableView {
                    Label("No Media Yet", systemImage: "film.stack")
                } description: {
                    Text("Pick videos and photos and choose a project. They come to EditDay on your Mac by themselves.")
                } actions: {
                    picker { Text("Pick Media") }.buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle("EditDay")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { picker { Label("Add", systemImage: "plus") } }
            ToolbarItem(placement: .topBarLeading) { Button { settings = true } label: { Label("Settings", systemImage: "gearshape") } }
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            model.add(items)
            picked = []
            // Copying a long video takes a while; the project can be chosen meanwhile.
            choosing = true
        }
        .refreshable { model.refresh() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if model.groups.contains(where: { $0.state != .onMac }) { await model.look() }
            }
        }
        .sheet(isPresented: $choosing) { ProjectPicker(model: model) }
        .sheet(isPresented: $settings) { PhoneSettings(model: model) }
        .sheet(isPresented: $pairing) {
            NavigationStack {
                PhoneConnectView(model: model).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pairing = false } } }
            }
            .onChange(of: model.shutOut) { _, out in if !out { pairing = false } }
        }
        #if DEBUG
        .task { choosing = PhoneDebug.shows("projects"); settings = PhoneDebug.shows("settings") }
        #endif
    }

    private func picker(@ViewBuilder label: @Sendable () -> some View) -> some View {
        // `.current` keeps the original quality.
        PhotosPicker(selection: $picked, selectionBehavior: .ordered, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current, label: label)
    }

    /// One thing at a time, the one that explains the others.
    @ViewBuilder private var trouble: some View {
        let sending = model.groups.contains { $0.state == .sending || $0.state == .waiting }
        if let notice = model.notice {
            Section {
                Label(notice, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("OK") { model.notice = nil }
            }
        }
        if model.shutOut {
            Section {
                Label("The server does not know this phone any more. What waits here is kept.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("Connect Again") { pairing = true }
            }
        } else if model.network.offline {
            Section { Label(sending ? "No network. Sending goes on by itself." : "No network.", systemImage: "wifi.slash").foregroundStyle(.secondary) }
        } else if sending, model.network.mobile, !model.mobileData {
            Section { Label("Waiting for Wi-Fi. Mobile data is off in the settings.", systemImage: "wifi").foregroundStyle(.secondary) }
        } else if model.problem == .unreachable {
            Section {
                Label("The server does not answer. Is it on, and is Tailscale on?" + (sending ? " Sending goes on by itself." : ""), systemImage: "server.rack")
                    .foregroundStyle(.secondary)
            }
        } else if let problem = model.problem {
            Section { Label(problem.message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        }
    }
}

/// Everything sent to one project: how far it is, and where it is now.
private struct GroupSection: View {
    let group: InboxGroup
    let model: PhoneModel
    @State private var open = false

    var body: some View {
        Section(group.project.title) {
            VStack(alignment: .leading, spacing: 8) {
                Label(words, systemImage: symbol).foregroundStyle(color)
                if group.sent < group.jobs.count { ProgressView(value: group.done) }
            }
            .padding(.vertical, 4)
            if case .stuck(let why) = group.state {
                if why == InboxError.unknownProject.message { Button("Choose Another Project") { model.chooseAgain(group) } } else if !model.shutOut {
                    Button("Try Again") { model.tryAgain() }
                }
            }
            DisclosureGroup(group.jobs.count == 1 ? "1 file" : "\(group.jobs.count) files", isExpanded: $open) {
                ForEach(group.jobs) { JobRow(job: $0, model: model) }
            }
            .foregroundStyle(.primary)
        }
    }

    private var words: String {
        switch group.state {
        case .stuck(let why): why
        case .waiting: "Waiting for the server"
        case .sending: "\(group.sent) of \(group.jobs.count) sent, \(group.done.formatted(.percent.precision(.fractionLength(0))))"
        case .onServer: "On your server. EditDay on the Mac gets it when it is open."
        case .onMac: "On your Mac"
        }
    }

    private var symbol: String {
        switch group.state {
        case .stuck: "exclamationmark.triangle"
        case .waiting: "clock"
        case .sending: "arrow.up"
        case .onServer: "server.rack"
        case .onMac: "checkmark"
        }
    }

    private var color: AnyShapeStyle {
        switch group.state {
        case .stuck: AnyShapeStyle(.orange)
        case .sending: AnyShapeStyle(.primary)
        default: AnyShapeStyle(.secondary)
        }
    }
}

private struct JobRow: View {
    let job: InboxJob
    let model: PhoneModel

    var body: some View {
        HStack(spacing: 12) {
            picture
            VStack(alignment: .leading, spacing: 4) {
                Text(job.name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if job.state == .sent { Image(systemName: "checkmark").foregroundStyle(.secondary).accessibilityHidden(true) }
        }
        .accessibilityElement(children: .combine)
        .swipeActions { Button(job.state == .sending ? "Stop" : "Remove", role: .destructive) { model.remove(job) } }
    }

    @ViewBuilder private var picture: some View {
        let _ = model.pictures
        if let image = UIImage(contentsOfFile: model.thumbnail(job).path) {
            Image(uiImage: image).resizable().scaledToFill().frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 4)).accessibilityHidden(true)
        } else {
            Image(systemName: job.kind == .photo ? "photo" : job.kind == .video ? "film" : "waveform").foregroundStyle(.secondary).frame(width: 40, height: 40)
                .accessibilityHidden(true)
        }
    }

    private var detail: String {
        let size = Int64(job.size).formatted(.byteCount(style: .file))
        return switch job.state {
        case .new: size
        case .sending: job.done > 0 ? "\(size), \(job.done.formatted(.percent.precision(.fractionLength(0))))" : size
        case .sent: "\(size), sent"
        }
    }
}
