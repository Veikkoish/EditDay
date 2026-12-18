import AppKit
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

private enum ExportTab: String, CaseIterable, Identifiable {
    case export = "Export", publish = "Publish"
    var id: String { rawValue }
}

struct ExportSheet: View {
    @Bindable var model: ProjectModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab = ExportTab.export
    @AppStorage(ExportFolder.key) private var folder = ExportFolder.defaultPath
    @State private var publishModel: PublishModel
    @State private var instagramModel: InstagramPublishModel
    @State private var tiktokModel: TikTokPublishModel

    init(model: ProjectModel) {
        self.model = model
        _publishModel = State(initialValue: PublishModel(directory: model.directory, paths: model.paths))
        _instagramModel = State(initialValue: InstagramPublishModel(directory: model.directory, paths: model.paths))
        _tiktokModel = State(initialValue: TikTokPublishModel(directory: model.directory, paths: model.paths))
    }

    /// The last export, while it still matches the project as it is now.
    private var finished: URL? {
        model.exportedVersion == model.version ? model.exportedFile : nil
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
            SegmentedBar(options: ExportTab.allCases, selection: $tab) { $0.rawValue }
            Group {
                switch tab {
                case .export: exportTab
                case .publish: publishTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            HStack {
                Button(model.renderProgress == nil ? "Close" : "Hide") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                actions
            }
        }
        .padding(20)
        .frame(width: 460, height: tab == .publish ? 530 : 340)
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
            .disabled(model.renderProgress != nil)
            if let progress = model.renderProgress {
                ProgressView(value: progress) {
                    Text("Exporting… \(progress.formatted(.percent.precision(.fractionLength(0))))")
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

    private var publishTab: some View {
        PublishPlatformSwitcher(youtube: publishModel, instagram: instagramModel, tiktok: tiktokModel)
    }

    @ViewBuilder private var actions: some View {
        switch tab {
        case .export:
            if let file = finished, model.renderProgress == nil {
                Button("Export Again") { model.render() }
                Button("Reveal in Finder") {
                    if FileManager.default.fileExists(atPath: file.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([file])
                    } else {
                        NSWorkspace.shared.open(file.deletingLastPathComponent())
                    }
                }
                .keyboardShortcut(.defaultAction)
            } else {
                Button("Export") { model.render() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.renderProgress != nil)
            }
        case .publish:
            PublishPlatformButton(youtube: publishModel, instagram: instagramModel, tiktok: tiktokModel)
        }
    }
}
