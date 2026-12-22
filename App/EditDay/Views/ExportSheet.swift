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
        return saved.isEmpty ? defaultPath : saved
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

    /// Copies a render into the folder. An existing file is never replaced; the copy gets " 2", " 3", …
    static func add(_ rendered: URL, to path: String) throws -> URL {
        let url = try url(path)
        let files = FileManager.default
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        let base = rendered.deletingPathExtension().lastPathComponent
        var target = url.appending(path: rendered.lastPathComponent)
        var n = 2
        while files.fileExists(atPath: target.path) {
            target = url.appending(path: "\(base) \(n).\(rendered.pathExtension)")
            n += 1
        }
        try files.copyItem(at: rendered, to: target)
        return target
    }
}

struct ExportSheet: View {
    @Bindable var model: ProjectModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PublishPlatform.key) private var platform = PublishPlatform.youtube
    private var platformID: String { platform.rawValue.lowercased() }
    @State private var issues: [ExportIssue]?
    @AppStorage(ExportFolder.key) private var folder = ExportFolder.defaultPath
    private var publishModel: PublishModel { model.youtubePublish }
    private var instagramModel: InstagramPublishModel { model.instagramPublish }
    private var tiktokModel: TikTokPublishModel { model.tiktokPublish }

    /// The last export, while it still matches the project as it is now.
    private var finished: URL? {
        model.exportedVersion == model.version && model.exportedPlatform == platformID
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
            captionCheck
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
                Label(file.lastPathComponent, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
            } else if model.content.captions.isEmpty {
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
            Button("Export Again") { model.render(platform: platformID) }.disabled(busy)
            Button("Reveal in Finder") {
                if FileManager.default.fileExists(atPath: file.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                } else {
                    NSWorkspace.shared.open(file.deletingLastPathComponent())
                }
            }
            .keyboardShortcut(.defaultAction)
        } else {
            Button("Export") { model.render(platform: platformID) }
                .keyboardShortcut(.defaultAction)
                .disabled(busy)
        }
        PublishPlatformButton(youtube: publishModel, instagram: instagramModel, tiktok: tiktokModel)
            .disabled(busy)
    }
}
