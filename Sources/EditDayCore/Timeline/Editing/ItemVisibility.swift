import Foundation

/// Switching one item on the timeline off and on again: a picture is hidden, a sound is muted. It keeps its place and settings.
public enum ItemVisibility {
    public enum Item: Equatable, Sendable {
        case picture(String), graphic(String), audio(UUID), manualCaption(String)
        /// The camera's own sound under a clip.
        case cameraSound(String)
    }

    /// Nil when the project has no such item.
    public static func isOff(_ item: Item, in project: Project) -> Bool? {
        switch item {
        case .picture(let id): cut(id, project).map { $0.hidden == true }
        case .cameraSound(let id): cut(id, project).map { $0.includeAudio == false }
        case .graphic(let id): project.cutaways.first { $0.id == id }.map { $0.hidden == true }
        case .audio(let id): project.audioMix?.tracks.first { $0.id == id }.map(\.level.muted)
        case .manualCaption(let id): project.captions.manual.first { $0.id == id }.map { $0.hidden == true }
        }
    }

    /// False when the project has no such item.
    public static func set(_ item: Item, off: Bool, in project: inout Project) -> Bool {
        guard isOff(item, in: project) != nil else { return false }
        switch item {
        case .picture(let id), .cameraSound(let id):
            // An untouched project has one implied clip; it is written down with its setting.
            var cuts = TimelineBuilder.effectiveCuts(project)
            for i in cuts.indices where cuts[i].id == id {
                if case .picture = item { cuts[i].hidden = off ? true : nil } else { cuts[i].includeAudio = off ? false : nil }
            }
            project.cuts = cuts
        case .graphic(let id):
            for i in project.cutaways.indices where project.cutaways[i].id == id { project.cutaways[i].hidden = off ? true : nil }
        case .audio(let id):
            project.audioMix = project.audioMix?.updatingTrack(id, muted: off)
        case .manualCaption(let id):
            for i in project.captions.manual.indices where project.captions.manual[i].id == id {
                project.captions.manual[i].hidden = off ? true : nil
            }
        }
        return true
    }

    private static func cut(_ id: String, _ project: Project) -> Cut? { TimelineBuilder.effectiveCuts(project).first { $0.id == id } }
}
