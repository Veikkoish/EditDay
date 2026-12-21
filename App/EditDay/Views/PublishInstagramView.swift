import EditDayPipeline
import SwiftUI

/// The Instagram side of the Publish tab.
struct PublishInstagramView: View {
    @Bindable var model: InstagramPublishModel
    /// Snapshots draw the text fields as plain boxes (`ImageRenderer` can't draw AppKit controls).
    var still = false

    @FocusState private var captionFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            account
            fields
            status
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await model.refresh() }
        .onDisappear { model.saveDraft() }
        .onChange(of: captionFocused) { old, _ in if old { model.saveDraft() } }
        .confirmationDialog("Post to @\(model.account ?? "") now? Reels are public immediately.",
                            isPresented: $model.confirmPost, presenting: model.account) { name in
            Button("Post to @\(name)") { model.post(to: name) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Post again to @\(model.account ?? "")?", isPresented: $model.confirmAgain,
                            presenting: model.account) { name in
            Button("Post Again") { model.post(to: name, again: true) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This project was already posted. Posting again creates a second public Reel.")
        }
        .confirmationDialog("Retry publishing to @\(model.attemptAccount ?? "")?", isPresented: $model.confirmRetry,
                            presenting: model.attemptAccount) { name in
            Button("Retry Publishing", role: .destructive) { model.post(to: name, retryPublish: true) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Only continue if you checked Instagram and the Reel is not there. Otherwise it can be posted twice.")
        }
    }

    private var account: some View {
        HStack {
            if model.connected {
                if model.accounts.count > 1, !still {
                    Picker("Account", selection: Binding(
                        get: { model.account ?? "" },
                        set: { if !$0.isEmpty { model.select($0) } }
                    )) {
                        if model.account == nil { Text("Choose an account").tag("") }
                        ForEach(model.accounts, id: \.self) { Text("@\($0)").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(unknownOutcome)
                } else {
                    Label(model.account.map { "@\($0)" } ?? "Instagram", systemImage: "person.crop.circle")
                }
                if let days = model.daysLeft, days < 7 {
                    Text("reconnect soon").font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Button("Reconnect") { model.connect() }
                Button("Disconnect") { model.disconnect() }
            } else {
                Text("Instagram").font(.subheadline.weight(.semibold))
                Spacer()
                if model.state == .disconnected {
                    Button("Connect") { model.connect() }
                }
            }
        }
        .controlSize(.small)
        .disabled(model.busy)
    }

    private var unknownOutcome: Bool {
        if case .unknownOutcome = model.state { true } else { false }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Caption").font(.subheadline.weight(.semibold))
                Spacer()
                counter(model.caption.filter { $0 == "#" }.count, 30, suffix: " #")
                counter(model.caption.filter { $0 == "@" }.count, 20, suffix: " @")
                counter(model.caption.count, 2200, suffix: "")
            }
            if still {
                Text(model.caption)
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .frame(maxWidth: .infinity, minHeight: 150, maxHeight: 150, alignment: .topLeading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            } else {
                TextEditor(text: $model.caption)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                    .focused($captionFocused)
            }
            if still {
                Label("Also show in feed", systemImage: "checkmark.square.fill")
            } else {
                Toggle("Also show in feed", isOn: $model.shareToFeed)
                    .onChange(of: model.shareToFeed) { _, _ in model.saveDraft() }
            }
        }
        .disabled(model.busy)
    }

    private func counter(_ value: Int, _ limit: Int, suffix: String) -> some View {
        Text("\(value)/\(limit)\(suffix)")
            .font(.caption).monospacedDigit()
            .foregroundStyle(value > limit ? Color.red : Color.secondary)
    }

    @ViewBuilder private var status: some View {
        switch model.state {
        case .loading, .ready:
            EmptyView()
        case .setupNeeded(let message):
            note(message)
        case .disconnected:
            note("Connect your Instagram Business or Creator account to post this video as a Reel.")
        case .needsAccount:
            note(model.accounts.isEmpty
                 ? "None of your Facebook Pages has a linked Instagram professional account."
                 : "Choose which Instagram account to post to.")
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
                note("Instagram is processing the video. This can take a few minutes.")
                Spacer()
                Button("Cancel Upload") { model.cancel() }.controlSize(.small)
            }
        case .unknownOutcome(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if let url = URL(string: "https://www.instagram.com/\(model.attemptAccount ?? "")") {
                        Link("Check Instagram", destination: url)
                    }
                    Spacer()
                    Button("Retry publishing…") { model.confirmRetry = true }
                        .controlSize(.small)
                        .disabled(!model.hasRender || !model.connected || model.attemptAccount == nil)
                }
            }
        case .done(let account, let permalink):
            HStack {
                Label("Posted to @\(account)", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if let link = permalink.flatMap(URL.init(string:)) { Link("Reel", destination: link) }
                Spacer()
                Button("Post again") { model.confirmAgain = true }
                    .controlSize(.small)
                    .disabled(!model.hasRender || !model.connected || model.account == nil)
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
