import AppKit
import AVFoundation
import EditDayPipeline
import EditDayServices
import SwiftUI
import UniformTypeIdentifiers

private enum MusicProvider: String, Codable, CaseIterable {
    case catalog = "Catalog", local = "Local", youtube = "YouTube", instagram = "Instagram", tiktok = "TikTok"

    var platform: String { rawValue.lowercased() }
    var url: URL? {
        switch self {
        case .local, .catalog: nil
        case .youtube: URL(string: "https://studio.youtube.com/")
        case .instagram: URL(string: "https://www.instagram.com/")
        case .tiktok: URL(string: "https://www.tiktok.com/music")
        }
    }
}

private struct MusicReference: Codable, Identifiable, Equatable {
    var id = UUID()
    var file: URL
    var title: String
    var artist = ""
    var category = ""
    var license = ""
    var attribution = ""
    var provider: MusicProvider
    var licensedPlatforms: [String]
}

struct MusicBrowser: View {
    let model: ProjectModel
    @AppStorage("musicLibrary.v1") private var library = Data()
    @AppStorage("musicBrowseFolder") private var browseFolder = ""
    @AppStorage("nativeSoundNotes.v1") private var nativeNotes = Data()
    @State private var provider = MusicProvider.catalog
    @State private var query = ""
    @State private var draft: MusicReference?
    @State private var player: AVPlayer?
    @State private var previewID: UUID?
    @State private var adding = false
    @State var tracks: [CatalogTrack] = []
    @State private var searching = false
    @State private var genre = ""
    @State private var previewTrack: String?
    @State private var cacheInfo = (bytes: 0, files: 0)
    private static let genres = ["Ambient", "Cinematic", "Electronic", "Acoustic", "Pop", "Rock", "Hip hop", "Jazz", "Classical"]

    private var records: [MusicReference] {
        (try? JSONDecoder().decode([MusicReference].self, from: library)) ?? []
    }

    private var matches: [MusicReference] {
        records.filter { item in
            item.provider == provider && (query.isEmpty || [item.title, item.category, item.artist]
                .contains(where: { $0.localizedCaseInsensitiveContains(query) }))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Music").font(.headline)
                Picker("Music source", selection: $provider) {
                    ForEach(MusicProvider.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().fixedSize()
                Spacer()
                Button { choose() } label: { Image(systemName: "plus") }
                    .help("Register a local audio file and its license")
            }
            HStack(spacing: 4) {
                TextField("Title, artist or category", text: $query)
                    .onSubmit { if provider == .catalog { Task { await search() } } }
                if provider == .catalog {
                    Picker("Genre", selection: $genre) {
                        Text("All genres").tag("")
                        ForEach(Self.genres, id: \.self) { Text($0).tag($0.lowercased()) }
                    }
                    .labelsHidden().fixedSize()
                    Button { Task { await search() } } label: { Image(systemName: "magnifyingglass") }
                        .disabled(searching).help("Search")
                }
            }
            .onChange(of: genre) { Task { await search() } }
            if let url = provider.url {
                Link(provider == .youtube ? "Open YouTube Studio" : "Open " + provider.rawValue, destination: url)
                if provider == .instagram || provider == .tiktok {
                    TextField("Sound to add in " + provider.rawValue, text: nativeNote)
                        .help("Save a sound title or link for manual finishing in the platform app")
                }
            }
            if provider == .catalog { catalog } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(matches) { item in
                        HStack(spacing: 4) {
                            Button { preview(item) } label: {
                                Image(systemName: previewID == item.id ? "stop.fill" : "play.fill")
                            }
                            .help("Preview " + item.title)
                            VStack(alignment: .leading) {
                                Text(item.title).lineLimit(1)
                                if !item.artist.isEmpty { Text(item.artist).foregroundStyle(.secondary).lineLimit(1) }
                            }
                            Spacer()
                            Button { add(item) } label: { Image(systemName: "plus.circle") }
                                .disabled(adding).help("Add to timeline")
                        }
                        .contextMenu {
                            Button("Edit Details…") { draft = item }
                            Button("Remove Library Reference") {
                                if item.id == previewID { stop() }
                                save(records.filter { $0.id != item.id })
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 60, maxHeight: .infinity)
            }
        }
        .font(.caption).controlSize(.small)
        .onChange(of: provider) { stop() }
        .onDisappear { stop() }
        .task { if tracks.isEmpty { await search() }; cacheInfo = musicLibrary.cacheUsage() }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            if let finished = event.object as? AVPlayerItem, finished === player?.currentItem { stop() }
        }
        .sheet(item: $draft) { item in
            MusicDetails(item: item) { updated in
                save(records.filter { $0.id != updated.id } + [updated])
            }
        }
    }

    private var nativeNote: Binding<String> {
        let key = model.directory.standardizedFileURL.path + "#" + provider.platform
        return Binding {
            ((try? JSONDecoder().decode([String: String].self, from: nativeNotes)) ?? [:])[key] ?? ""
        } set: { value in
            var notes = (try? JSONDecoder().decode([String: String].self, from: nativeNotes)) ?? [:]
            notes[key] = value.isEmpty ? nil : value
            if let data = try? JSONEncoder().encode(notes) { nativeNotes = data }
        }
    }

    private func save(_ items: [MusicReference]) {
        do { library = try JSONEncoder().encode(items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) }
        catch { model.errorMessage = error.localizedDescription }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie]
        if !browseFolder.isEmpty { panel.directoryURL = URL(fileURLWithPath: browseFolder) }
        guard panel.runModal() == .OK, let file = panel.url else { return }
        browseFolder = file.deletingLastPathComponent().path
        draft = MusicReference(file: file, title: file.deletingPathExtension().lastPathComponent,
                               provider: provider, licensedPlatforms: provider == .local ? [] : [provider.platform])
    }

    private func preview(_ item: MusicReference) {
        let playing = previewID == item.id
        stop()
        guard !playing else { return }
        guard FileManager.default.isReadableFile(atPath: item.file.path) else {
            model.errorMessage = "Audio file is unavailable: " + item.file.lastPathComponent
            return
        }
        model.playback.pause()
        player = AVPlayer(url: item.file)
        previewID = item.id
        player?.play()
    }

    private func stop() { player?.pause(); player = nil; previewID = nil; previewTrack = nil }

    private func add(_ item: MusicReference) {
        guard !adding else { return }
        stop()
        adding = true
        let base = model.base
        Task {
            defer { adding = false }
            _ = await model.commit { session throws(PipelineError) in
                try await session.importAudio(file: item.file, referenceSource: nil, expected: base,
                                              licensedPlatforms: item.licensedPlatforms, attribution: item.attribution)
            }
        }
    }
}

extension MusicBrowser {
    private var musicLibrary: MusicLibrary { MusicLibrary(paths: model.paths) }

    @ViewBuilder var catalog: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                if searching && tracks.isEmpty { ProgressView().controlSize(.small) }
                ForEach(tracks) { track in
                    HStack(spacing: 4) {
                        Button { previewCatalog(track) } label: {
                            Image(systemName: previewTrack == track.id ? "stop.fill" : "play.fill")
                        }
                        .help("Preview (streams, nothing is saved)")
                        VStack(alignment: .leading) {
                            Text(track.title).lineLimit(1)
                            Text([track.artist, track.license, Duration.seconds(track.duration).formatted(.time(pattern: .minuteSecond))]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                                .foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button { addCatalog(track) } label: { Image(systemName: "plus.circle") }
                            .disabled(adding).help("Download and add to the timeline")
                    }
                    .contextMenu {
                        if let page = track.pageURL { Link("Open Source Page", destination: page) }
                    }
                }
                if !searching && tracks.isEmpty { Text("No usable tracks found.").foregroundStyle(.secondary) }
            }
        }
        .frame(minHeight: 60, maxHeight: .infinity)
        HStack {
            Text("Cache " + Int64(cacheInfo.bytes).formatted(.byteCount(style: .file)))
                .foregroundStyle(.secondary)
            Spacer()
            Button("Clear") { musicLibrary.clearCache(); cacheInfo = musicLibrary.cacheUsage() }
                .disabled(cacheInfo.files == 0).help("Delete downloaded catalog tracks. Tracks already in projects are kept.")
        }
    }

    func search() async {
        searching = true
        defer { searching = false }
        do { tracks = try await musicLibrary.search(query, genre: genre.isEmpty ? nil : genre) }
        catch { model.errorMessage = error.message }
    }

    func previewCatalog(_ track: CatalogTrack) {
        let playing = previewTrack == track.id
        stop()
        guard !playing else { return }
        model.playback.pause()
        player = AVPlayer(url: track.url)
        previewTrack = track.id
        player?.play()
    }

    func addCatalog(_ track: CatalogTrack) {
        guard !adding else { return }
        stop()
        adding = true
        Task {
            defer { adding = false }
            do throws(PipelineError) {
                let file = try await musicLibrary.file(for: track)
                cacheInfo = musicLibrary.cacheUsage()
                let base = model.base
                _ = await model.commit { session throws(PipelineError) in
                    try await session.importAudio(file: file, referenceSource: nil, expected: base,
                                                  licensedPlatforms: CatalogTrack.platforms,
                                                  attribution: track.credit.isEmpty ? nil : track.credit)
                }
            } catch { model.errorMessage = error.message }
        }
    }
}

private struct MusicDetails: View {
    @State var item: MusicReference
    let save: (MusicReference) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            TextField("Title", text: $item.title)
            TextField("Artist", text: $item.artist)
            TextField("Category", text: $item.category)
            TextField("License or permission", text: $item.license)
            TextField("Required credits", text: $item.attribution)
            ForEach([MusicProvider.youtube, .instagram, .tiktok], id: \.self) { platform in
                Toggle("Licensed for " + platform.rawValue, isOn: Binding {
                    item.licensedPlatforms.contains(platform.platform)
                } set: { enabled in
                    item.licensedPlatforms.removeAll { $0 == platform.platform }
                    if enabled { item.licensedPlatforms.append(platform.platform) }
                })
            }
            HStack {
                Button("Cancel") { dismiss() }
                Button("Save") { save(item); dismiss() }
                    .disabled(item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              item.license.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || item.licensedPlatforms.isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 360)
    }
}
