import AppKit
import EditDayCore
import EditDayPipeline
import SwiftUI

/// Where finished videos go. Editable in the export sheet; `~/Movies/editday-exports` by default.
enum ExportFolder {
    static let key = "exportFolder"
    static let defaultPath = "~/Movies/editday-exports"

    static var path: String {
        let saved = UserDefaults.standard.string(forKey: key)?.trimmingCharacters(in: .whitespaces) ?? ""
        return saved.isEmpty || isGoneTemporary(saved) ? defaultPath : saved
    }

    /// A folder of a temporary place that has been emptied (an old test run saved one). Videos must not go there: macOS deletes them.
    private static func isGoneTemporary(_ path: String) -> Bool {
        guard ["/tmp/", "/private/tmp/", "/var/folders/"].contains(where: path.hasPrefix) else { return false }
        return !FileManager.default.fileExists(atPath: (path as NSString).deletingLastPathComponent)
    }

    static func url(_ path: String) throws -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            throw CocoaError(.fileWriteInvalidFileName, userInfo: [
                NSLocalizedDescriptionKey: "The folder must start with / or ~.",
            ])
        }
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    /// Copies a render, and its subtitles and cover under the same name, into the folder. An existing file is never replaced; the copy
    /// gets " 2", " 3", …
    static func add(_ rendered: URL, subtitles: URL? = nil, cover: URL? = nil, to path: String) throws -> URL {
        let url = try url(path)
        let files = FileManager.default
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        let base = rendered.deletingPathExtension().lastPathComponent
        var target = url.appending(path: rendered.lastPathComponent)
        var n = 2
        /// "video.fi.srt" beside "video.mp4" keeps its language.
        func beside(_ file: URL) -> URL? {
            guard let subtitles else { return nil }
            let name = subtitles.lastPathComponent, ending = name.hasPrefix(base + ".") ? String(name.dropFirst(base.count)) : ".srt"
            return url.appending(path: file.deletingPathExtension().lastPathComponent + ending)
        }
        func picture(_ file: URL) -> URL? {
            cover.map { url.appending(path: file.deletingPathExtension().lastPathComponent + "-cover." + $0.pathExtension) }
        }
        func taken(_ file: URL) -> Bool {
            files.fileExists(atPath: file.path) || [beside(file), picture(file)].contains { $0.map { files.fileExists(atPath: $0.path) } == true }
        }
        while taken(target) {
            target = url.appending(path: "\(base) \(n).\(rendered.pathExtension)")
            n += 1
        }
        try files.copyItem(at: rendered, to: target)
        if let subtitles, let copy = beside(target) { try files.copyItem(at: subtitles, to: copy) }
        if let cover, let copy = picture(target) { try files.copyItem(at: cover, to: copy) }
        return target
    }
}

/// What an export contains besides the picture and sound.
struct ExportOptions: Equatable {
    var captions = true
    var subtitles = false
    var size = ExportSize.standard
}

struct ExportSheet: View {
    @Bindable var model: ProjectModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PublishPlatform.key) private var platform = PublishPlatform.youtube
    private var platformID: String { platform.rawValue.lowercased() }
    @State private var issues: [ExportIssue]?
    @AppStorage(ExportFolder.key) private var folder = ExportFolder.defaultPath
    /// Not remembered: a forgotten switch would leave the captions out of the next video.
    @State private var burnsCaptions = true
    @AppStorage("exportSubtitles") private var savesSubtitles = false
    /// Not remembered either: 4K takes longer and is seldom wanted.
    @State var size = ExportSize.standard
    /// Drawn already, for snapshots.
    var cover: CGImage?
    private var options: ExportOptions { ExportOptions(captions: burnsCaptions, subtitles: savesSubtitles, size: size) }
    private var publishModel: PublishModel { model.youtubePublish }
    private var instagramModel: InstagramPublishModel { model.instagramPublish }
    private var tiktokModel: TikTokPublishModel { model.tiktokPublish }

    /// The last export, while it still matches the project as it is now.
    private var finished: URL? {
        model.exportedVersion == model.version && model.exportedPlatform == platformID && model.exportedOptions == options
            && model.exportedTrackSignature == model.timeline.trackState.renderSignature ? model.exportedFile : nil
    }

    private var busy: Bool {
        model.renderProgress != nil || publishModel.busy || instagramModel.busy || tiktokModel.busy
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = try? ExportFolder.url(ExportFolder.path)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = (url.path as NSString).abbreviatingWithTildeInPath
    }

    var body: some View {
        VStack(spacing: 16) {
            ScrollView {
                VStack(spacing: 16) {
                    exportTab
                    Divider()
                    publishTab
                }
            }
            HStack {
                Button(model.renderProgress == nil ? "Close" : "Hide") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if model.renderProgress != nil {
                    Button(model.renderCancelling ? "Cancelling…" : "Cancel Export") { model.cancelRender() }
                        .disabled(!model.canCancelRender)
                }
                Spacer()
                actions
            }
        }
        .padding(20)
        .frame(width: 540, height: 610)
        .onAppear { if !SnapshotMode.isRequested, folder != ExportFolder.path { folder = ExportFolder.path } }
        .task(id: "\(model.version) \(platformID) \(model.timeline.trackState.renderSignature)") {
            let content = model.content, dir = model.directory, platform = platformID
            let found = await Task.detached { ExportChecks.run(content, projectDir: dir, platform: platform).issues }.value
            if !Task.isCancelled { issues = found }
        }
        .task(id: model.renderProgress == nil) {
            await publishModel.refresh()
            await instagramModel.refresh()
            await tiktokModel.refresh()
        }
    }

    private var exportTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.title).font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                Text("Save to").font(.subheadline.weight(.semibold))
                HStack {
                    TextField(ExportFolder.defaultPath, text: $folder)
                        .textFieldStyle(.roundedBorder)
                    Button("Choose…") { chooseFolder() }
                }
            }
            .disabled(busy)
            sizeChoice.disabled(busy)
            if !model.content.shownCaptions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Show captions in the video", isOn: $burnsCaptions)
                    Toggle("Save subtitles for YouTube (.srt)", isOn: $savesSubtitles)
                    if let language = model.content.shownTranslation {
                        Text("Both in \(language.name), as chosen in Text > Captions.").font(.caption).foregroundStyle(.secondary)
                    }
                    if !burnsCaptions {
                        Text("Only for the exported file. Publish always uploads the video with captions.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(busy)
            }
            CoverControls(model: model, picture: cover).disabled(busy)
            if burnsCaptions, !model.platforms.isEmpty { captionCheck }
            ExportCheckList(issues: issues, disabled: busy, show: showInPreview)
            let tracks = model.content.inputs.project.audioMix?.forPlatform(platformID).tracks.filter { !$0.level.muted } ?? []
            Text("\(platform.rawValue) audio mix · " + (tracks.isEmpty ? "Video audio settings only" : tracks.map(\.name).joined(separator: ", ")))
                .font(.caption).foregroundStyle(.secondary)
            if let progress = model.renderProgress {
                ProgressView(value: progress) {
                    Text(model.renderCancelling ? "Cancelling export…" : "Exporting… \(progress.formatted(.percent.precision(.fractionLength(0))))")
                        .monospacedDigit()
                }
            } else if let error = model.exportError {
                ScrollView {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let file = finished {
                Button { model.revealExport(file) } label: { Label(file.lastPathComponent, systemImage: "checkmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.green).pointerStyle(.link).help("Show it in Finder")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sizeChoice: some View {
        let format = model.content.inputs.project.format, sizes = ExportSize.allCases.filter { $0.pixels(format) != nil }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Size").font(.subheadline.weight(.semibold))
            HStack(spacing: 12) {
                if sizes.count > 1 {
                    Picker("Size", selection: $size) { ForEach(sizes, id: \.self) { Text(Self.title($0, format)).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                } else { Text(Self.title(.standard, format)) }
                Text("\(format.fps.formatted()) fps").font(.callout).foregroundStyle(.secondary)
            }
            if size == .uhd {
                Text(model.content.timeline.footageDetail(model.content.inputs.project.sources).sentence
                    + " It takes several times as long. Publish uploads the usual size, so export that too.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let footage = AgentEdits.offer(model.content.inputs.project) {
                Text("The footage is \(footage.title) fps. The button on the preview changes the video's rate.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private static func title(_ size: ExportSize, _ format: EditDayCore.Format) -> String {
        let pixels = size.pixels(format).map { "\($0.width) × \($0.height)" } ?? ""
        return size == .uhd ? "4K · " + pixels : pixels
    }

    private func showInPreview(_ time: Double) {
        model.playback.pause()
        model.playback.seek(to: time)
        model.timeline.follow(time)
        dismiss()
    }

    private var captionCheck: some View {
        let destination: PreviewMode = platform == .youtube ? .shorts : platform == .instagram ? .reels : .tiktok
        let zone: Platform.ID = platform == .youtube ? .shorts : platform == .instagram ? .instagram : .tiktok
        let flagged = model.captionViolations[zone] ?? []
        return VStack(alignment: .leading, spacing: 6) {
            if !model.captionBoundsReady {
                Label("Checking caption placement…", systemImage: "hourglass")
                    .foregroundStyle(.secondary)
            } else if let first = flagged.first {
                Label("\(counted(flagged.count, "caption")) may be covered by platform controls.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Button("Review in Preview") {
                    model.previewMode = destination
                    model.showSafeZones = true
                    showInPreview(first.outputStart)
                }
                .disabled(busy)
            } else if model.content.shownCaptions.isEmpty {
                Label("No captions to check", systemImage: "text.bubble")
                    .foregroundStyle(.secondary)
            } else {
                Label("Captions clear of the estimated safe-zone boundaries", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
    }

    private var publishTab: some View {
        PublishPlatformSwitcher(youtube: publishModel, instagram: instagramModel, tiktok: tiktokModel)
    }

    @ViewBuilder private var actions: some View {
        if let file = finished, model.renderProgress == nil {
            Button("Export Again") { model.render(platform: platformID, options: options) }.disabled(busy)
            Button("Reveal in Finder") { model.revealExport(file) }
            .keyboardShortcut(.defaultAction)
        } else {
            Button("Export") { model.render(platform: platformID, options: options) }
                .keyboardShortcut(.defaultAction)
                .disabled(busy)
        }
        PublishPlatformButton(youtube: publishModel, instagram: instagramModel, tiktok: tiktokModel)
            .disabled(busy)
    }
}
