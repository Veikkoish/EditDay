import AppKit
import EditDayCore
import EditDayPipeline
import EditDayServices
import Foundation

/// The Images tab: a found picture is downloaded, then placed with one strict edit.
extension ProjectModel {
    /// The selected photo or video, which a found picture can replace.
    var replaceableOverlay: Cutaway? {
        guard case .graphic(let id) = timeline.selected else { return nil }
        return content.inputs.project.cutaways.first { $0.id == id && $0.kind != .motion }
    }

    /// Opens the Images tab with the words this picture was found with, or its name. Searches only when told to.
    func findAnother(for cutaway: Cutaway) {
        timeline.selected = .graphic(cutaway.id)
        let source = cutaway.asset.flatMap { AssetSource.load(for: directory.appendingPathComponent($0)) }
        images.query = source?.query ?? cutaway.name ?? ""
        mediaTab = .images
    }

    func place(_ candidate: AssetCandidate, _ place: PicturePlace) {
        guard !refusesLocked(place) else { return }
        // The search field gives up the keyboard, so Space plays instead of typing.
        NSApp?.keyWindow?.makeFirstResponder(nil)
        images.download(candidate) { [weak self] result in
            switch result {
            case .success(let file): await self?.put(file, place)
            case .failure(let error): self?.errorMessage = error.message
            }
        }
    }

    private func put(_ file: URL, _ clicked: PicturePlace) async {
        // An edit that is still saving would refuse this one.
        while timeline.committing || captionStyleBusy || answeringSuggestion {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        await sync()
        guard images.isOpen, !refusesLocked(clicked) else { return }
        let base = base, before = Set(content.inputs.project.cutaways.map(\.id)), place: PicturePlace
        do throws(PipelineError) { place = try clicked.now(in: content) } catch { errorMessage = error.message; return }
        let placed = await commit { session throws(PipelineError) in try await session.placePicture(file, place, expected: base) }
        guard placed else { return }
        if case .replace = place { statusLine = "Picture replaced"; return }
        statusLine = "Picture added"
        if let added = content.inputs.project.cutaways.first(where: { !before.contains($0.id) }) { timeline.selected = .graphic(added.id) }
    }

    private func refusesLocked(_ place: PicturePlace) -> Bool {
        let locked = if case .replace(let id, _) = place { timeline.isLocked(.graphic(id)) } else { timeline.trackState.locked.contains(0) }
        if locked { statusLine = "The track is locked. Unlock it to place a picture." }
        return locked
    }
}
