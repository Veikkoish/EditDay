import AVFoundation
import EditDayPipeline
import EditDayServices
import SwiftUI

extension MusicBrowser {
    var musicLibrary: MusicLibrary { MusicLibrary(paths: model.paths) }

    private var artists: [ArtistCount] { MusicLibrary.artists(in: tracks) }

    @ViewBuilder var catalog: some View {
        if !artists.isEmpty || searchedArtist != nil { artistBar }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                if searching && tracks.isEmpty { ProgressView().controlSize(.small) }
                ForEach(MusicLibrary.filter(tracks, artist: artist)) { trackRow($0) }
                if !searching && MusicLibrary.filter(tracks, artist: artist).isEmpty { Text("No usable tracks found.").foregroundStyle(.secondary) }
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

    /// Artist browse: pick a creator from the results to filter them, or ask the catalog for more of their tracks.
    private var artistBar: some View {
        HStack(spacing: 4) {
            Picker("Artist", selection: $artist) {
                Text("All artists").tag("")
                ForEach(artists) { Text($0.name + " (\($0.count))").tag($0.name) }
            }
            .labelsHidden().fixedSize()
            Button { searchedArtist = artist; Task { await search() } } label: { Image(systemName: "person.crop.circle.badge.plus") }
                .disabled(artist.isEmpty || searching).help("Find more tracks by this artist")
            if let searchedArtist {
                Text("by " + searchedArtist).foregroundStyle(.secondary).lineLimit(1)
                Button { newSearch() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).help("Back to the normal search")
            }
            Spacer(minLength: 0)
        }
    }

    /// A fresh text/genre search: forgets any artist restriction.
    func newSearch() {
        searchedArtist = nil
        artist = ""
        Task { await search() }
    }

    func trackRow(_ track: CatalogTrack) -> some View {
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

    func search() async {
        searching = true
        defer { searching = false }
        do {
            tracks = try await musicLibrary.search(query, genre: genre.isEmpty ? nil : genre, artist: searchedArtist)
            if !artist.isEmpty, !tracks.contains(where: { $0.artist.localizedCaseInsensitiveCompare(artist) == .orderedSame }) { artist = "" }
        }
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
