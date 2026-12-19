import EditDayCore

extension ProjectSession {
    /// Set an overlay transform as one strict edit. Identity clears the optional field.
    @discardableResult
    public func setOverlayTransform(id: String, transform: OverlayTransform,
                                    expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard transform.isValid else { throw .user("Invalid overlay transform.") }
        return try await edit(command: "overlay-transform", expected: expected) { project, _ throws(PipelineError) in
            let index = try Self.cutawayIndex(id, in: project)
            project.cutaways[index].transform = transform.isIdentity ? nil : transform
            return "Updated overlay \(id) transform"
        }
    }
}
