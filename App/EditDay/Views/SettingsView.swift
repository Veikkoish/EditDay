import AppKit
import EditDayCore
import EditDayGraphics
import EditDayPipeline
import SwiftUI

struct SettingsView: View {
    @AppStorage("defaultPreviewMode") private var platform = "reels"
    @AppStorage("defaultCaptionStyle") private var caption = "default"
    @AppStorage("defaultCameraGainDB") private var cameraGain = 0.0
    @AppStorage("mediaBrowseFolder") private var browseFolder = ""
    @AppStorage("didReadQuickStart") private var guideRead = false
    @State private var bytes: Int64 = 0
    @State private var chats: (bytes: Int64, projects: Int) = (0, 0)
    @State private var busy = false
    @State private var error: String?
    @State private var showSetup = false
    var paths = EditDayPaths()
    var snapshot = false
    /// For snapshots, which run no tasks.
    var speech: SpeechLanguagesReport?

    var body: some View {
        Group {
            if snapshot {
                VStack(alignment: .leading, spacing: 12) { fields }.padding(20)
            } else {
                Form { fields }.formStyle(.grouped)
            }
        }
        .frame(width: 500, height: 480)
        .task { await refresh() }
        .sheet(isPresented: $showSetup) { SetupDefaultsView() }
        .onChange(of: caption) { _, _ in UserDefaults.standard.removeObject(forKey: "customCaptionDefault") }
        .onChange(of: platform) { _, value in
            let selected: PublishPlatform = value == "tiktok" ? .tiktok : value == "shorts" ? .youtube : .instagram
            UserDefaults.standard.set(selected.rawValue, forKey: PublishPlatform.key)
        }
    }

    private var fields: some View {
        Group {
            Section("Defaults") {
                Picker("Platform", selection: $platform) {
                    Text("Instagram Reels").tag("reels")
                    Text("TikTok").tag("tiktok")
                    Text("YouTube Shorts").tag("shorts")
                }
                Picker("Caption style for new projects", selection: $caption) {
                    Text("Default").tag("default")
                    ForEach(StyleLoader.presets) { Text($0.name).tag($0.id) }
                }
                ValueStepper(title: "Camera sound for new projects", value: cameraGain, range: CameraSoundDefault.range, step: 1,
                             format: { $0 == 0 ? "Full" : "\($0.formatted(.number.precision(.fractionLength(0)))) dB" },
                             onChange: { cameraGain = $0 })
                    .uiTestID("default-camera-sound")
            }
            SpeechSettings(paths: paths, report: speech)
            Section("Media") {
                HStack {
                    Text(browseFolder.isEmpty ? "No default browse folder" : browseFolder).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose…") { chooseFolder() }
                }
                Button("Reveal Browse Folder") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: browseFolder))
                }.disabled(browseFolder.isEmpty)
            }
            Section("Cache") {
                Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                HStack {
                    Button("Reveal in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: paths.cacheDir.path) }
                    Button("Clear Cache") { clear() }.disabled(busy || bytes == 0)
                }
                Text("Downloaded cache files can be fetched again. Project media and undo history are kept.")
                    .font(.caption).foregroundStyle(.secondary)
                if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
            Section("Agent Conversations") {
                Text(chats.projects == 0 ? "None yet"
                    : "\(ByteCountFormatter.string(fromByteCount: chats.bytes, countStyle: .file)) in \(counted(chats.projects, "project"))")
                Text("Kept with each project until you delete them there. Claude Code also keeps its own copies, for 30 days unless you changed that.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button("Set Up Defaults…") { showSetup = true }
            Button("Show Quick Start Again") { guideRead = false }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if !browseFolder.isEmpty { panel.directoryURL = URL(fileURLWithPath: browseFolder) }
        if panel.runModal() == .OK, let url = panel.url { browseFolder = url.path }
    }

    private func refresh() async {
        let paths = paths
        bytes = await Task.detached { CacheMaintenance(paths: paths).bytes() }.value
        chats = await Task.detached { ProjectLibrary.chatSize(paths: paths) }.value
    }

    private func clear() {
        busy = true
        let paths = paths
        Task {
            error = await Task.detached { () -> String? in
                do throws(PipelineError) { try CacheMaintenance(paths: paths).clear(); return nil }
                catch { return error.message }
            }.value
            await refresh()
            busy = false
        }
    }
}
