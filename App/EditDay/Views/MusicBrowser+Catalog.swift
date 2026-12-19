import AVFoundation
import EditDayPipeline
import EditDayServices
import SwiftUI

struct CatalogSearchContext: Equatable {
    var query: String
    var genre: String
    var artist: String?
}

extension MusicBrowser {
    var musicLibrary: MusicLibrary { MusicLibrary(paths: model.paths) }

    private var artists: [ArtistCount] { MusicLibrary.artists(in: tracks) }

    @ViewBuilder var catalog: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                if searching && tracks.isEmpty { ProgressView().controlSize(.small) }
                ForEach(MusicLibrary.filter(tracks, artist: artist)) { trackRow($0) }
                if let _ = nextPage, catalogContext != nil {
                    Button("Load More") { loadMore() }.disabled(searching)
                }
                if !searching && nextPage == nil && MusicLibrary.filter(tracks, artist: artist).isEmpty {
                    Text("No usable catalog tracks found.").foregroundStyle(.secondary)
                    if !query.isEmpty || !genre.isEmpty || !artist.isEmpty || searchedArtist != nil {
                        Button("Clear Search") {
                            query = ""
                            if genre.isEmpty { newSearch() } else { genre = "" }
                        }
                    }
                }
            }
        }
        .frame(minHeight: 60, maxHeight: .infinity)
    }

    /// Artist browse: pick a creator from the results to filter them, or ask the catalog for more of their tracks.
    var artistBar: some View {
        HStack(spacing: 4) {
            Picker("Artist", selection: $artist) {
                Text("All artists").tag("")
                ForEach(artists) { Text($0.name + " (\($0.count))").tag($0.name) }
            }
            .labelsHidden().fixedSize()
            Button { searchedArtist = artist; search() } label: { Image(systemName: "person.crop.circle.badge.plus") }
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
        search()
    }

    func trackRow(_ track: CatalogTrack) -> some View {
        HStack(spacing: 4) {
            Button { previewCatalog(track) } label: {
                Image(systemName: previewTrack == track.id ? "stop.fill" : "play.fill")
            }
            .help("Preview (streams, nothing is saved)")
            VStack(alignment: .leading) {
                Text(track.title).lineLimit(1)
                Text([track.artist, track.catalogSource.title, track.isSoundEffect ? "Sound effect" : "",
                      track.duration > 0 ? Duration.seconds(track.duration).formatted(.time(pattern: .minuteSecond)) : ""]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button { addCatalog(track) } label: { Image(systemName: "plus.circle") }
                .disabled(adding).help(track.catalogSource == .local ? "Add to timeline" : "Download and add to the timeline")
        }
        .contextMenu {
            if let page = track.pageURL { Link("Open Source Page", destination: page) }
        }

    }

    /// Only the latest request may update the browser after an asynchronous search.
    func search() {
        let id = UUID()
        searchID = id
        searching = true
        nextPage = nil
        catalogContext = nil
        let context = CatalogSearchContext(query: query, genre: genre, artist: searchedArtist)
        Task {
            defer { if searchID == id { searching = false } }
            do throws(PipelineError) {
                let page = try await musicLibrary.searchCatalog(context.query, genre: context.genre.isEmpty ? nil : context.genre,
                                                                artist: context.artist, source: sourceFilter)
                guard searchID == id else { return }
                stop()
                tracks = MusicSearch.merging([], with: page.tracks)
                catalogContext = context
                nextPage = page.nextPage
                sourceCursors = page.nextSources
                catalogNotes = page.notes
                if !artist.isEmpty, !tracks.contains(where: { $0.artist.localizedCaseInsensitiveCompare(artist) == .orderedSame }) {
                    artist = ""
                }
            } catch {
                guard searchID == id else { return }
                model.errorMessage = error.message
            }
        }
    }

    func loadMore() {
        guard !searching, let number = nextPage, let context = catalogContext else { return }
        let id = searchID
        searching = true
        Task {
            defer { if searchID == id { searching = false } }
            do throws(PipelineError) {
                let page = try await musicLibrary.searchCatalog(context.query, genre: context.genre.isEmpty ? nil : context.genre,
                                                                artist: context.artist, source: sourceFilter, cursors: sourceCursors)
                guard searchID == id, catalogContext == context, nextPage == number else { return }
                stop()
                tracks = MusicSearch.merging(tracks, with: page.tracks)
                nextPage = page.nextPage
                sourceCursors = page.nextSources
                catalogNotes = page.notes
            } catch {
                guard searchID == id else { return }
                model.errorMessage = error.message
            }
        }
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
        if track.catalogSource == .local {
            stop()
            addFile(track.url)
            return
        }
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
                                                  attribution: track.credit.isEmpty ? nil : track.credit)
                }
            } catch { model.errorMessage = error.message }
        }
    }
}
