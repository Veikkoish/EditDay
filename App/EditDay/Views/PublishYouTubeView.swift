import EditDayPipeline
import SwiftUI

/// The Publish tab of the export sheet.
struct PublishYouTubeView: View {
    @Bindable var model: PublishModel
    /// Snapshots draw the text fields as plain boxes (`ImageRenderer` can't draw AppKit controls).
    var still = false

    private enum Field: Hashable { case title, description }
    @FocusState private var focus: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            account
            fields
            status
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await model.refresh() }
        .onDisappear { model.saveDrafts() }
        .onChange(of: focus) { old, _ in if old != nil { model.saveDrafts() } }
        .confirmationDialog("Upload this video again?", isPresented: $model.confirmAgain) {
            Button("Upload Again") { model.publish(again: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This project is already on YouTube. Uploading again creates a second video.")
        }
    }

    private var account: some View {
        HStack {
            if model.connected {
                Label(model.channel ?? "YouTube", systemImage: "person.crop.circle")
                Spacer()
                Button("Reconnect") { model.connect() }
                Button("Disconnect") { model.disconnect() }
            } else {
                Text("YouTube").font(.subheadline.weight(.semibold))
                Spacer()
                if model.state == .disconnected {
                    Button("Connect") { model.connect() }
                }
            }
        }
        .controlSize(.small)
        .disabled(locked)
    }

    private var locked: Bool {
        switch model.state {
        case .connecting, .uploading: true
        default: false
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Title").font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(model.title.unicodeScalars.count)/100")
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(model.title.unicodeScalars.count > 100 ? Color.red : Color.secondary)
            }
            if still {
                box(model.title.isEmpty ? "Video title" : model.title, height: 24)
            } else {
                TextField("Video title", text: $model.title)
                    .textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .title)
            }
            Text("Description").font(.subheadline.weight(.semibold)).padding(.top, 4)
            if still {
                box(model.description, height: 110)
            } else {
                TextEditor(text: $model.description)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                    .focused($focus, equals: .description)
            }
            HStack {
                Text("Visibility").font(.subheadline.weight(.semibold))
                Spacer()
                if still {
                    box(model.privacy.rawValue.capitalized, height: 22).frame(width: 130)
                } else {
                    Picker("Visibility", selection: $model.privacy) {
                        ForEach(YouTubePrivacy.allCases) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
        }
        .disabled(locked)
    }

    private func box(_ text: String, height: CGFloat) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder private var status: some View {
        switch model.state {
        case .setupNeeded(let message):
            note(message)
        case .disconnected:
            note("Connect your YouTube channel to publish this video.")
        case .connecting:
            HStack {
                note("Finish signing in in your browser…")
                Spacer()
                Button("Cancel") { model.cancel() }.controlSize(.small)
            }
        case .connected, .ready:
            EmptyView()
        case .noCurrentRender:
            note("Publishing will render this version first.")
        case .uploading(let progress):
            HStack {
                ProgressView(value: model.preparingRender ? model.work?.fraction : progress) {
                    Text(model.preparingRender ? "Rendering current version…" : "Uploading… \(progress.formatted(.percent.precision(.fractionLength(0))))")
                        .font(.caption).monospacedDigit()
                }
                .progressViewStyle(.circular)
                Button("Cancel Upload") { model.cancel() }.controlSize(.small)
            }
        case .done(let upload):
            HStack {
                Label("Published\(upload.privacy.map { " (\($0))" } ?? "")", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if let link = upload.url.flatMap(URL.init(string:)) { Link("Video", destination: link) }
                if let link = upload.studioURL.flatMap(URL.init(string:)) { Link("Studio", destination: link) }
                Spacer()
                Button("Upload again") { model.confirmAgain = true }
                    .controlSize(.small)
                    .disabled(!model.hasRender || !model.connected)
            }
        case .failed(let message, let reconnect):
            HStack(alignment: .top) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red).textSelection(.enabled)
                Spacer()
                if reconnect {
                    Button("Reconnect") { model.connect() }.controlSize(.small)
                } else {
                    if model.offerAgain {
                        Button("Upload again") { model.confirmAgain = true }.controlSize(.small)
                    }
                    Button("OK") { model.dismissError() }.controlSize(.small)
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
