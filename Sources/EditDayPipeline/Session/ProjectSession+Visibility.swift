import EditDayCore

extension ProjectSession {
    /// Switches items on the timeline off or on (see `ItemVisibility`) as one edit. Command `hide`.
    @discardableResult
    public func setOff(_ items: [ItemVisibility.Item], off: Bool, name: String, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "hide", expected: expected) { project, _ throws(PipelineError) in
            for item in items where !ItemVisibility.set(item, off: off, in: &project) { throw Self.staleEdit }
            return "\(off ? "hid" : "showed") \(name)"
        }
    }
}
