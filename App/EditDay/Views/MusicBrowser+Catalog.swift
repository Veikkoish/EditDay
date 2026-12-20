import AVFoundation
import EditDayPipeline
import EditDayCore
import EditDayServices
import SwiftUI

extension MusicBrowser {
    @ViewBuilder var catalog: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                if searching && tracks.isEmpty { ProgressView().controlSize(.small) }
                ForEach(tracks) { trackRow($0) }
                if nextPage != nil {
                    Button("Load More") { loadMore() }.disabled(searching)
                }
                if !searching && nextPage == nil && tracks.isEmpty {
                    Text(query.isEmpty ? "No audio files in the music folder." : "No matching audio files.")
                        .foregroundStyle(.secondary)
                    if !query.isEmpty { Button("Clear Search") { query = ""; newSearch() } }
                    Button("Choose Music Folder…") { showCatalogOptions = true }
                }
            }
        }
        .frame(minHeight: 60, maxHeight: .infinity)
    }

    func newSearch() { search() }

    func trackRow(_ track: CatalogTrack) -> some View {
        HStack(spacing: 6) {
            Button { previewCatalog(track) } label: {
                Image(systemName: previewTrack == track.id ? "stop.fill" : "play.fill")
            }
            .help("Preview")
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).lineLimit(1)
                MusicWaveform(url: track.url, progress: previewTrack == track.id ? previewProgress : nil) {
                    previewCatalog(track, from: $0)
                }
                .frame(height: 22)
            }
            Button { addCatalog(track) } label: { Image(systemName: "plus.circle") }
                .disabled(adding).help("Add to timeline")
        }
    }

    /// Only the latest request may update the browser after the folder scan.
    func search(page number: Int = 1) {
        if number != 1 {
            let page = MusicLibrary.page(catalogSnapshot, number: number)
            tracks = MusicLibrary.merging(tracks, with: page.tracks)
            nextPage = page.nextPage
            return
        }
        let id = UUID()
        searchID = id
        searching = true
        nextPage = nil
        let (text, folder) = (query, libraryFolder)
        Task {
            let snapshot = await Task.detached { MusicLibrary().scan(text, folder: folder) }.value
            guard searchID == id else { return }
            searching = false
            catalogSnapshot = snapshot
            let page = MusicLibrary.page(snapshot, number: 1)
            stop()
            tracks = page.tracks
            nextPage = page.nextPage
            catalogNotes = page.notes
        }
    }

    func loadMore() {
        guard !searching, let number = nextPage else { return }
        search(page: number)
    }

    /// Plays `track`; `fraction` (0...1) starts or jumps there. A plain press on the playing track stops it.
    func previewCatalog(_ track: CatalogTrack, from fraction: Double? = nil) {
        if previewTrack == track.id, let fraction, let player {
            seek(player, fraction: fraction)
            return
        }
        let playing = previewTrack == track.id
        stop()
        guard !playing || fraction != nil else { return }
        model.playback.pause()
        let next = AVPlayer(url: track.url)
        player = next
        previewTrack = track.id
        previewProgress = fraction ?? 0
        if let fraction { seek(next, fraction: fraction, startPlaying: true) } else { next.play() }
    }

    private func seek(_ player: AVPlayer, fraction: Double, startPlaying: Bool = false) {
        pendingPlay = pendingPlay || startPlaying
        seekTask?.cancel()
        player.currentItem?.cancelPendingSeeks()
        previewProgress = fraction
        seekTask = Task { @MainActor in
            guard let item = player.currentItem else { seekTask = nil; return }
            let duration = (try? await item.asset.load(.duration))?.seconds
            guard !Task.isCancelled else { return }
            if let duration, let seconds = PlaybackSeek.seconds(fraction: fraction, duration: duration) {
                _ = await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                                      toleranceBefore: .zero, toleranceAfter: .zero)
            }
            guard !Task.isCancelled else { return }
            if pendingPlay { player.play(); pendingPlay = false }
            seekTask = nil
        }
    }

    func updateProgress() {
        guard seekTask == nil, previewTrack != nil, let player, let item = player.currentItem,
              item.duration.seconds.isFinite, item.duration.seconds > 0,
              player.currentTime().seconds.isFinite else { return }
        previewProgress = min(1, max(0, player.currentTime().seconds / item.duration.seconds))
    }

    func addCatalog(_ track: CatalogTrack) {
        stop()
        addFile(track.url)
    }
}
