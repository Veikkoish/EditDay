import EditDayCore

extension ProjectSession {
    /// Set an overlay transform as one strict edit. Identity clears the optional field.
    @discardableResult
    public func setOverlayTransform(id: String, transform: OverlayTransform,
                                    expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard transform.isValid else { throw .user("Invalid overlay transform.") }
        return try await edit(command: "overlay-transform", expected: expected) { project, _ throws(PipelineError) in
            let index = try Self.cutawayIndex(id, in: project)
            guard project.cutaways[index].transformKeyframes?.isEmpty != false else {
                throw .user("This overlay is animated. Edit its keyframes or clear them first.")
            }
            project.cutaways[index].transform = transform.isIdentity ? nil : transform
            return "Updated overlay \(id) transform"
        }
    }
}

extension ProjectSession {
    /// Replace the shared transform track. An empty track restores the overlay's static transform.
    @discardableResult
    public func setOverlayKeyframes(id: String, keys: [OverlayKeyframe],
                                    expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard keys.allSatisfy(\.isValid) else { throw .user("Invalid overlay keyframe.") }
        let ordered = KeyframeCurve.ordered(keys)
        return try await edit(command: "overlay-keyframes", expected: expected) { project, _ throws(PipelineError) in
            let index = try Self.cutawayIndex(id, in: project)
            project.cutaways[index].transformKeyframes = ordered.isEmpty ? nil : ordered
            return "Updated overlay \(id) keyframes"
        }
    }
}
