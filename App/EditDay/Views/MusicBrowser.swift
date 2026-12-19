import AppKit
import AVFoundation
import EditDayPipeline
import EditDayServices
import SwiftUI
import UniformTypeIdentifiers

struct MusicBrowser: View {
    let model: ProjectModel
    /// Fixed catalog results for `--snapshot` (ImageRenderer cannot draw pickers or scroll views).
    var still: [CatalogTrack]?
    @AppStorage("musicLibrary.v1") private var library = Data()
    @AppStorage("musicBrowseFolder") private var browseFolder = ""
    @AppStorage("nativeSoundNotes.v1") private var nativeNotes = Data()
    @State private var provider = MusicProvider.catalog
    @State var query = ""
    @State private var draft: MusicReference?
    @State var player: AVPlayer?
    @State private var previewID: UUID?
    @State var adding = false
    @State var tracks: [CatalogTrack] = []
    @State var searching = false
    @State var searchID = UUID()
    @State var catalogContext: CatalogSearchContext?
    @State var nextPage: Int?
    @State var genre = ""
    /// Artist chosen from the result list (filters locally) and the one the last search asked Openverse for.
    @State var artist = ""
    @State var searchedArtist: String?
    @State var previewTrack: String?
    @State var cacheInfo = (bytes: 0, files: 0)
    init(model: ProjectModel, still: [CatalogTrack]? = nil) {
        self.model = model
        self.still = still
        _tracks = State(initialValue: still ?? [])
    }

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
        if still != nil { stillBody } else { liveBody }
    }

    private var stillBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Music").font(.headline)
                chip("Catalog")
                Spacer()
                Image(systemName: "plus")
            }
            HStack(spacing: 4) {
                Text("Title, artist or category").foregroundStyle(.tertiary)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                chip("All genres")
                Image(systemName: "magnifyingglass")
            }
            HStack(spacing: 4) {
                chip(artist.isEmpty ? "All artists" : artist)
                Image(systemName: "person.crop.circle.badge.plus")
                Spacer(minLength: 0)
            }
            ForEach(MusicLibrary.filter(tracks, artist: artist)) { trackRow($0) }
            Spacer(minLength: 0)
        }
        .font(.caption)
    }

    private func chip(_ text: String) -> some View {
        Text(text + " ▾").padding(.horizontal, 6).padding(.vertical, 2)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
    }

    private var liveBody: some View {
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
                    .onSubmit { if provider == .catalog { newSearch() } }
                if provider == .catalog {
                    Picker("Genre", selection: $genre) {
                        Text("All genres").tag("")
                        ForEach(Self.genres, id: \.self) { Text($0).tag($0.lowercased()) }
                    }
                    .labelsHidden().fixedSize()
                    Button { newSearch() } label: { Image(systemName: "magnifyingglass") }
                        .disabled(searching).help("Search")
                }
            }
            .onChange(of: genre) { if provider == .catalog { newSearch() } }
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
                    if matches.isEmpty {
                        if !query.isEmpty {
                            Text("No matching audio references.").foregroundStyle(.secondary)
                            Button("Clear Search") { query = "" }
                        } else {
                            Text("No " + provider.rawValue + " audio registered.").foregroundStyle(.secondary)
                            Button("Register Audio…") { choose() }
                        }
                    }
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
        .onChange(of: provider) {
            invalidateSearch()
            stop()
            query = ""
            if provider == .catalog, tracks.isEmpty { search() }
        }
        .onDisappear { invalidateSearch(); stop() }
        .task {
            if provider == .catalog, tracks.isEmpty { search() }
            cacheInfo = musicLibrary.cacheUsage()
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            if let finished = event.object as? AVPlayerItem, finished === player?.currentItem { stop() }
        }
        .sheet(item: $draft) { item in
            MusicDetails(item: item) { updated in
                save(records.filter { $0.id != updated.id } + [updated])
            }
        }
    }

    func invalidateSearch() {
        searchID = UUID()
        searching = false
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

    func stop() { player?.pause(); player = nil; previewID = nil; previewTrack = nil }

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
