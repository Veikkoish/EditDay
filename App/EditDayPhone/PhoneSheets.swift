import EditDayInboxKit
import SwiftUI

struct ProjectPicker: View {
    let model: PhoneModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""

    var body: some View {
        NavigationStack {
            List {
                Section("New Project") {
                    HStack {
                        TextField("Name", text: $title).onSubmit(make).submitLabel(.send)
                        Button("Create", action: make).disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if !model.projects.wanted.isEmpty {
                    Section("Not on the Mac Yet") {
                        ForEach(model.projects.wanted) { project in Button(project.title) { choose(project, wanted: true) }.foregroundStyle(.primary) }
                    }
                }
                Section("On the Mac") {
                    ForEach(model.projects.projects) { project in Button(project.title) { choose(project, wanted: false) }.foregroundStyle(.primary) }
                    if model.projects.projects.isEmpty { Text("The Mac has not sent its projects yet.").foregroundStyle(.secondary) }
                }
            }
            .navigationTitle(heading).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Later") { dismiss() } } }
        }
    }

    private var heading: String {
        let count = model.new.count + model.copying
        return count == 1 ? "Send 1 File to" : "Send \(count) Files to"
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

struct PhoneSettings: View {
    @Bindable var model: PhoneModel
    @Environment(\.dismiss) private var dismiss
    @State private var leaving = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    LabeledContent("Address", value: model.host ?? "")
                    if let status = model.status {
                        LabeledContent("Free Space", value: Int64(status.free).formatted(.byteCount(style: .file)))
                        LabeledContent("Last Backup", value: status.backup.map { Date(timeIntervalSince1970: $0).formatted(.relative(presentation: .named)) } ?? "Never")
                    }
                }
                Section { Toggle("Use Mobile Data", isOn: $model.mobileData) } footer: { Text("When off, sending waits for Wi-Fi.") }
                Section { Button("Clear What Was Sent") { model.clearSent() }.disabled(!model.jobs.contains { $0.state == .sent }) } footer: {
                    Text("Only the list on this phone. The media stays in Photos and on the server.")
                }
                Section { Button("Disconnect", role: .destructive) { leaving = true } }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await model.loadStatus() }
            .confirmationDialog("Disconnect from \(model.host ?? "")?", isPresented: $leaving, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) { model.disconnect(); dismiss() }
            } message: { Text("This phone loses its access. What waits here is kept and sent when you connect again.") }
        }
    }
}
