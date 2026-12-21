import EditDayPipeline
import SwiftUI

/// The TikTok side of the Publish tab.
struct PublishTikTokView: View {
    @Bindable var model: TikTokPublishModel
    /// Snapshots draw the text fields as plain boxes (`ImageRenderer` can't draw AppKit controls).
    var still = false

    @FocusState private var captionFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            account
            fields
            status
            if let notice = model.notice { note(notice) }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await model.refresh() }
        .onDisappear { model.saveDraft() }
        .onChange(of: captionFocused) { old, _ in if old { model.saveDraft() } }
        .confirmationDialog("Send this video to TikTok again?", isPresented: $model.confirmAgain) {
            Button("Send Again") { model.publish(again: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This project was already sent to your TikTok inbox. Sending again creates a second draft.")
        }
    }

    private var account: some View {
        HStack {
            if model.connected {
                Label(model.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? "TikTok", systemImage: "person.crop.circle")
                Spacer()
                Button("Reconnect") { model.connect() }
                Button("Disconnect") { model.disconnect() }
            } else {
                Text("TikTok").font(.subheadline.weight(.semibold))
                Spacer()
                if model.state == .disconnected {
                    Button("Connect") { model.connect() }
                }
            }
        }
        .controlSize(.small)
        .disabled(model.busy)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Caption").font(.subheadline.weight(.semibold))
            if still {
                Text(model.caption)
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .frame(maxWidth: .infinity, minHeight: 140, maxHeight: 140, alignment: .topLeading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            } else {
                TextEditor(text: $model.caption)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                    .focused($captionFocused)
            }
            note("The video goes to your TikTok inbox as a draft. TikTok does not accept the caption; it is copied for you to paste.")
            if !model.sandboxNote.isEmpty { note(model.sandboxNote) }
        }
        .disabled(model.busy)
    }

    @ViewBuilder private var status: some View {
        switch model.state {
        case .loading, .ready:
            EmptyView()
        case .setupNeeded(let message):
            note(message)
        case .disconnected:
            note("Connect your TikTok account to send this video to your inbox.")
        case .connecting:
            HStack {
                note("Finish signing in in your browser…")
                Spacer()
                Button("Cancel") { model.cancel() }.controlSize(.small)
            }
        case .noCurrentRender:
            note("Publishing will render this version first.")
        case .uploading(let progress):
            HStack {
                ProgressView(value: model.preparingRender ? model.work?.fraction : min(1, progress)) {
                    Text(model.preparingRender ? "Rendering current version…" : "Uploading… \(progress.formatted(.percent.precision(.fractionLength(0))))")
                        .font(.caption).monospacedDigit()
                }
                .progressViewStyle(.circular)
                Button("Cancel Upload") { model.cancel() }.controlSize(.small)
            }
        case .processing:
            HStack {
                ProgressView().controlSize(.small)
                note("TikTok is processing the video.")
                Spacer()
                Button("Cancel Upload") { model.cancel() }.controlSize(.small)
            }
        case .done:
            VStack(alignment: .leading, spacing: 6) {
                Label("Sent to your TikTok inbox", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                note(TikTokUploadResult.instruction)
                HStack {
                    Button("Copy caption") { model.copyCaption() }.disabled(model.caption.isEmpty)
                    Spacer()
                    Button("Send again") { model.confirmAgain = true }
                        .disabled(!model.hasRender || !model.connected)
                }
                .controlSize(.small)
            }
        case .failed(let message, let reconnect):
            HStack(alignment: .top) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red).textSelection(.enabled)
                Spacer()
                if reconnect {
                    Button("Reconnect") { model.connect() }.controlSize(.small)
                } else {
                    Button("OK") { model.dismissError() }.controlSize(.small)
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
