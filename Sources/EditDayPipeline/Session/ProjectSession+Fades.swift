import EditDayCore

extension ProjectSession {
    /// Picture-only fades; audio tracks have separate fade settings in their mix.
    @discardableResult
    public func setOverlayFades(id: String, fades: ClipFades, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard fades.isValid else { throw .user("Fade times must be between 0 and 10 seconds.") }
        return try await edit(command: "overlay-fades", expected: expected) { project, _ throws(PipelineError) in
            let index = try Self.cutawayIndex(id, in: project)
            project.cutaways[index].fades = fades.fadeIn == 0 && fades.fadeOut == 0 ? nil : fades
            return "Overlay \(id): fades \(fades.fadeIn) / \(fades.fadeOut) s"
        }
    }
}
