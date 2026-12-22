import EditDayCore

/// Camera moves over a photo or video overlay, and marks drawn on it.
extension ProjectSession {
    /// Replaces the camera path. No keys restores the plain cover fit. Command `overlay-camera`.
    @discardableResult
    public func setCamera(id: String, keys: [CameraKeyframe], expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard keys.allSatisfy(\.isValid) else { throw .user("Invalid camera keyframe.") }
        let ordered = KeyframeCurve.ordered(keys)
        return try await edit(command: "overlay-camera", expected: expected) { project, _ throws(PipelineError) in
            let index = try Self.pictureOverlay(id, in: project)
            project.cutaways[index].camera = ordered.isEmpty ? nil : ordered
            return ordered.isEmpty ? "Cleared camera move" : "Updated camera move"
        }
    }

    /// Replaces the marks drawn on the picture. Command `overlay-highlights`.
    @discardableResult
    public func setHighlights(id: String, highlights: [PictureHighlight], expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard highlights.allSatisfy(\.isValid), Set(highlights.map(\.id)).count == highlights.count else {
            throw .user("Invalid highlight.")
        }
        return try await edit(command: "overlay-highlights", expected: expected) { project, _ throws(PipelineError) in
            let index = try Self.pictureOverlay(id, in: project)
            project.cutaways[index].highlights = highlights.isEmpty ? nil : highlights
            return highlights.isEmpty ? "Cleared highlights" : "Updated highlights"
        }
    }

    private static func pictureOverlay(_ id: String, in project: Project) throws(PipelineError) -> Int {
        let index = try cutawayIndex(id, in: project)
        guard project.cutaways[index].kind == .photo || project.cutaways[index].kind == .video else {
            throw .user("Camera moves and highlights work on photos and videos.")
        }
        return index
    }
}
