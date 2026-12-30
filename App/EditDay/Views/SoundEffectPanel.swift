import AVFoundation
import AppKit
import EditDayCore
import EditDayPipeline
import SwiftUI

/// Finds sound effects by what they are for, and puts them at the playhead.
struct SoundEffectPanel: View {
    let model: ProjectModel
    @State var browser = SoundBrowser()
    /// Drawn without controls that a snapshot cannot show.
    var still = false
    @State private var player: AVPlayer?
    @State private var playing: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if still { StillField(text: browser.query) } else {
                    TextField("Search sound effects", text: $browser.query).textFieldStyle(.roundedBorder)
                        .onSubmit { stop(); browser.search() }
                }
                IconButton("magnifyingglass", help: "Search") { stop(); browser.search() }
                    .disabled(browser.query.trimmingCharacters(in: .whitespaces).isEmpty)
                IconButton("folder", help: "Show your sound effects folder. Files you put there come first.") { showFolder() }
            }
            FlowLayout(spacing: 4) {
                ForEach(SoundEffectKind.allCases) { kind in kindButton(kind) }
            }
            if let kind = browser.kind {
                Text("For \(kind.use).").font(.caption).foregroundStyle(.secondary)
            }
            if let note = browser.note { Text(note).font(.caption).foregroundStyle(.secondary) }
            list.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            if let done = event.object as? AVPlayerItem, done === player?.currentItem { stop() }
        }
    }

    private func kindButton(_ kind: SoundEffectKind) -> some View {
        let selected = browser.kind == kind
        return Button { stop(); browser.search(kind) } label: {
            Text(kind.title).font(.caption).padding(.horizontal, 8).padding(.vertical, 4)
                .foregroundStyle(selected ? Surface.accent : .primary)
                .background(selected ? Surface.accent.opacity(0.15) : Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("For \(kind.use)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var list: some View {
        switch browser.phase {
        case .idle: EmptyHint(text: "Choose what the sound is for, or search.")
        case .searching: if still { EmptyHint(text: "Searching…") } else { ProgressView("Searching…").controlSize(.small) }
        case .nothing(let text): EmptyHint(text: "No sounds found for “\(text)”. Try one short word.")
        case .failed(let message): EmptyHint(text: message)
        case .found: if still { rows } else { ScrollView { rows } }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(browser.results) { sound in row(sound) }
        }
    }

    private func row(_ sound: SoundResult) -> some View {
        HStack(spacing: 8) {
            IconButton(playing == sound.id ? "stop.fill" : "play.fill", help: playing == sound.id ? "Stop" : "Listen") { listen(sound) }
            VStack(alignment: .leading, spacing: 0) {
                Text(sound.title).font(.callout).lineLimit(1)
                Text(sound.path != nil ? "In your folder" : "Free to use, no credit needed").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if sound.seconds > 0 { Text(String(format: "%.1f s", sound.seconds)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            IconButton("plus.circle", help: "Add at the playhead, under the voice") { add(sound) }
                .disabled(browser.loading != nil || model.content.duration <= 0)
        }
    }

    private func showFolder() {
        guard let folder = browser.folder else { return }
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            model.errorMessage = "Cannot make the folder \(folder.path): \(error.localizedDescription)"
            return
        }
        NSWorkspace.shared.open(folder)
    }

    private func stop() {
        player?.pause()
        (player, playing) = (nil, nil)
    }

    private func listen(_ sound: SoundResult) {
        let again = playing == sound.id
        stop()
        guard !again else { return }
        model.playback.pause()
        playing = sound.id
        Task {
            do throws(PipelineError) {
                let url = try await browser.address(of: sound)
                // Another one was chosen meanwhile.
                guard playing == sound.id else { return }
                player = AVPlayer(url: url)
                player?.play()
            } catch {
                if playing == sound.id { stop() }
                model.errorMessage = error.message
            }
        }
    }

    private func add(_ sound: SoundResult) {
        stop()
        // Where the playhead is now, not where it is when the sound has loaded.
        let time = model.playback.time
        Task {
            do throws(PipelineError) {
                guard let placement = try await browser.placement(sound, at: time) else { return }
                let base = model.base
                let added = await model.commit { session throws(PipelineError) in
                    try await session.addSoundEffects([placement], expected: base).snapshot
                }
                if added { model.statusLine = "Sound effect added" }
            } catch { model.errorMessage = error.message }
        }
    }
}
