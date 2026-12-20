import AppKit
import AVFoundation
import EditDayPipeline
import EditDayServices
import SwiftUI

struct MusicBrowser: View {
    let model: ProjectModel
    /// Fixed results for `--snapshot` (ImageRenderer cannot draw pickers or scroll views).
    var still: [CatalogTrack]?
    @State var query = ""
    @State var player: AVPlayer?
    @State var adding = false
    @State var tracks: [CatalogTrack] = []
    @State var catalogSnapshot = CatalogPage(tracks: [], nextPage: nil)
    @State var searching = false
    @State var searchID = UUID()
    @State var nextPage: Int?
    @State var catalogNotes: [String] = []
    @State var previewTrack: String?
    @State var previewProgress = 0.0
    @State var seekTask: Task<Void, Never>?
    @State var pendingPlay = false
    @State var showCatalogOptions = false
    /// Folder searched by the browser; blank means `MusicLibrary.defaultFolder`.
    @AppStorage("musicLibraryFolder") var libraryFolder = ""
    init(model: ProjectModel, still: [CatalogTrack]? = nil) {
        self.model = model
        self.still = still
        _tracks = State(initialValue: still ?? [])
    }

    var body: some View {
        if still != nil { stillBody } else { liveBody }
    }

    private var stillBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Music").font(.headline)
                chip("Library")
                Spacer(minLength: 0)
                Image(systemName: "ellipsis.circle")
                Image(systemName: "plus")
            }
            HStack(spacing: 4) {
                Text("Title, artist or category").foregroundStyle(.tertiary)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                Image(systemName: "magnifyingglass")
            }
            ForEach(tracks) { trackRow($0) }
            Spacer(minLength: 0)
        }
        .font(.caption)
    }

    private func chip(_ text: String) -> some View {
        Text(text + " ▾").padding(.horizontal, 6).padding(.vertical, 2)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
    }

    private var catalogOptions: some View {
        Button { showCatalogOptions.toggle() } label: {
            Image(systemName: catalogNotes.isEmpty ? "folder" : "exclamationmark.triangle")
        }
        .help("Music folder")
        .popover(isPresented: $showCatalogOptions) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Music folder").font(.headline)
                Text(MusicLibrary.folder(libraryFolder).path).lineLimit(2).truncationMode(.middle)
                    .foregroundStyle(.secondary)
                ForEach(catalogNotes, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Button("Change…") { chooseFolder() }
                    Button("Show in Finder") { NSWorkspace.shared.open(MusicLibrary.folder(libraryFolder)) }
                    Button("Use Default") { libraryFolder = ""; newSearch() }.disabled(libraryFolder.isEmpty)
                }
                Text("Searches audio files in this folder and its subfolders. Files are used in place, never copied or changed.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption).padding(12).frame(width: 300, alignment: .leading)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = MusicLibrary.folder(libraryFolder)
        panel.prompt = "Use Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        libraryFolder = url.path
        newSearch()
    }

    private var liveBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text("Music").font(.headline).fixedSize()
                    searchField.frame(minWidth: 140, idealWidth: 240, maxWidth: 360)
                    searchButton
                    catalogOptions
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) { Text("Music").font(.headline); Spacer(); catalogOptions }
                    HStack(spacing: 6) { searchField; searchButton }
                }
            }
            catalog
        }
        .font(.caption).controlSize(.small)
        .onDisappear { invalidateSearch(); stop() }
        .task { if tracks.isEmpty { search() } }
        .task(id: previewTrack) {
            guard previewTrack != nil else { return }
            while !Task.isCancelled {
                updateProgress()
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            if let finished = event.object as? AVPlayerItem, finished === player?.currentItem { stop() }
        }
    }

    private var searchField: some View {
        TextField("Search file names", text: $query).onSubmit { newSearch() }
    }

    private var searchButton: some View {
        Button { newSearch() } label: { Image(systemName: "magnifyingglass") }
            .disabled(searching).help("Search")
    }

    func invalidateSearch() {
        searchID = UUID()
        searching = false
    }

    func stop() {
        seekTask?.cancel(); seekTask = nil; pendingPlay = false
        player?.currentItem?.cancelPendingSeeks()
        player?.pause(); player = nil; previewTrack = nil
    }

    func addFile(_ file: URL) {
        guard !adding else { return }
        stop()
        adding = true
        let base = model.base
        Task {
            defer { adding = false }
            _ = await model.commit { session throws(PipelineError) in
                try await session.importAudio(file: file, referenceSource: nil, expected: base, attribution: nil)
            }
        }
    }
}
