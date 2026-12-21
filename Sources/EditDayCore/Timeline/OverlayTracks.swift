import Foundation

public enum OverlayTracks {
    /// Removes a lane's clips. Deleting a video track also closes the gap: the tracks above it move down one.
    public static func delete(lane: Int, project: inout Project) {
        project.cutaways.removeAll { $0.lane == lane }
        guard lane < 0 else { return }
        for i in project.cutaways.indices where project.cutaways[i].lane < lane { project.cutaways[i].lane += 1 }
    }
}
