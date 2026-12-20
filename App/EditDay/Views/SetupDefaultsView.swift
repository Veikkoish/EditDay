import AppKit
import EditDayGraphics
import SwiftUI

/// Optional local defaults for new projects. Changes are saved only on completion.
struct SetupDefaultsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    @State private var platform = "reels"
    @State private var caption = "default"
    @State private var media = ""
    @State private var export = ExportFolder.defaultPath
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Set Up Defaults").font(.title2.bold())
            Text("Step \(step + 1) of 3").font(.caption).foregroundStyle(.secondary)
            Divider()
            Group {
                switch step {
                case 0:
                    Text("Choose the folders you use most.").font(.headline)
                    folderRow("Media", path: media, fallback: "Last used folder") { media = $0 }
                    folderRow("Exports", path: export, fallback: ExportFolder.defaultPath) { export = $0 }
                case 1:
                    Text("Choose a starting look.").font(.headline)
                    Picker("Preview platform", selection: $platform) {
                        Text("Instagram Reels").tag("reels")
                        Text("TikTok").tag("tiktok")
                        Text("YouTube Shorts").tag("shorts")
                    }
                    Picker("Caption style for new projects", selection: $caption) {
                        Text("Default").tag("default")
                        ForEach(StyleLoader.presets) { Text($0.name).tag($0.id) }
                    }
                    Text("You can change these for each project.")
                        .font(.caption).foregroundStyle(.secondary)
                default:
                    Text("Ready to edit").font(.headline)
                    Text("Your footage and edits stay on this Mac. Optional services can be set up later when you need them.")
                    Text("You can revisit these defaults in Settings.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            HStack {
                Button("Skip") { dismiss() }
                Spacer()
                if step > 0 { Button("Back") { step -= 1 } }
                Button(step == 2 ? "Save Defaults" : "Next") {
                    if step == 2 { save(); dismiss() } else { step += 1 }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 440, height: 300)
        .onAppear { load() }
    }

    private func folderRow(_ title: String, path: String, fallback: String,
                           update: @escaping (String) -> Void) -> some View {
        HStack {
            Text(title).font(.subheadline.weight(.semibold))
            Text(path.isEmpty ? fallback : path).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                if !path.isEmpty, let url = try? ExportFolder.url(path) { panel.directoryURL = url }
                if panel.runModal() == .OK, let url = panel.url {
                    update((url.path as NSString).abbreviatingWithTildeInPath)
                }
            }
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        let defaults = UserDefaults.standard
        platform = defaults.string(forKey: "defaultPreviewMode") ?? "reels"
        caption = defaults.string(forKey: "defaultCaptionStyle") ?? "default"
        media = defaults.string(forKey: "mediaBrowseFolder") ?? ""
        export = ExportFolder.path
    }

    private func save() {
        let defaults = UserDefaults.standard
        if caption != (defaults.string(forKey: "defaultCaptionStyle") ?? "default") {
            defaults.removeObject(forKey: "customCaptionDefault")
        }
        defaults.set(caption, forKey: "defaultCaptionStyle")
        defaults.set(platform, forKey: "defaultPreviewMode")
        let publish: PublishPlatform = platform == "tiktok" ? .tiktok : platform == "shorts" ? .youtube : .instagram
        defaults.set(publish.rawValue, forKey: PublishPlatform.key)
        if !media.isEmpty { defaults.set(media, forKey: "mediaBrowseFolder") }
        defaults.set(export, forKey: ExportFolder.key)
    }
}
