import AppKit
import EditDayCore
import EditDayPipeline
import EditDayServices
import SwiftUI

/// Finds pictures on the web and puts them on the timeline, with their source and license in sight.
struct ImagePanel: View {
    let model: ProjectModel
    /// Drawn without controls that a snapshot cannot show.
    var still = false

    private var search: ImageSearch { model.images }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            controls.padding(12)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let result = search.selectedResult {
                Divider()
                ImageDetails(model: model, result: result)
            }
        }
    }

    private var controls: some View {
        @Bindable var search = search
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if still {
                    StillField(text: search.query)
                } else {
                    TextField("Search for a picture", text: $search.query)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { search.search() }
                        .accessibilityIdentifier("image-query")
                }
                IconButton("magnifyingglass", help: "Search") { search.search() }
                    .disabled(search.query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            SegmentedBar(options: ImageSearch.Source.allCases, selection: $search.source, label: \.title, help: \.note)
            Text(search.source.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if search.waiting { Text("Still searching…").font(.caption).foregroundStyle(.secondary) }
            if let problem = search.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch search.phase {
        case .idle: EmptyHint(text: "Search for something your video talks about.")
        case .searching:
            if still { EmptyHint(text: "Searching…") } else { ProgressView("Searching…").controlSize(.small) }
        case .nothing(let query): EmptyHint(text: "No pictures found for “\(query)”.")
        case .failed(let message): EmptyHint(text: message)
        case .found: if still { grid.frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped() } else { ScrollView { grid } }
        }
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 112, maximum: 200), spacing: 8)], alignment: .leading, spacing: 12) {
            ForEach(search.results, id: \.id) { result in
                ImageTile(result: result, image: search.thumbnails[result.id], selected: search.selected == result.id) {
                    search.selected = result.id
                }
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 12)
    }
}

private struct ImageTile: View {
    let result: AssetCandidate
    let image: CGImage?
    let selected: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 4) {
                Color.primary.opacity(0.08)
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .overlay {
                        if let image {
                            Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        } else {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                Text(result.title.isEmpty ? "Untitled" : result.title).font(.caption).lineLimit(1)
                if let size = result.size { Text(size).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1) }
                Text(result.shortLicense).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(4)
            .background(selected ? Surface.accent.opacity(0.15) : Color.primary.opacity(hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(result.title)
        .accessibilityLabel([result.title, result.size, result.shortLicense].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("image-result")
    }
}

/// Where a picture comes from, what its license asks for, and the places it can go.
private struct ImageDetails: View {
    let model: ProjectModel
    let result: AssetCandidate

    private var busy: Bool { model.images.downloading != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(result.title.isEmpty ? "Untitled" : result.title).font(.headline).lineLimit(1)
                if let size = result.size { Text("\(size) pixels").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                Text(result.licenseLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if let page = result.page {
                    Button("Open Its Page") { NSWorkspace.shared.open(page) }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(Surface.accent)
                        .help(page.absoluteString)
                        .accessibilityAddTraits(.isLink)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { actions }
                VStack(alignment: .leading, spacing: 8) { actions }
            }
            .controlSize(.small)
            .disabled(busy)
            if busy { Text("Downloading…").font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }

    @ViewBuilder private var actions: some View {
        Button("Add at Playhead") { model.place(result, .playhead(model.playback.time, in: model.content)) }
            .buttonStyle(.borderedProminent)
            .disabled(model.content.map.entries.isEmpty)
            .help("Show it for 3 s from the playhead")
            .accessibilityIdentifier("image-add")
        if let words = model.selection {
            Button("Add over \(counted(words.count, "Word"))") { model.place(result, .words(words, digest: model.content.wordsDigest)) }
                .help("Show it while the selected words are said")
        }
        if let overlay = model.replaceableOverlay {
            Button("Replace Selected") { model.place(result, .replace(id: overlay.id, asset: overlay.asset)) }
                .help("Put it in place of the selected \(overlay.kind.rawValue)")
        }
    }
}
