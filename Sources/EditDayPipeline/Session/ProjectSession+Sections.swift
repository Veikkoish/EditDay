import EditDayCore

extension ProjectSession {
    @discardableResult
    public func applySection(_ section: CompositionSection, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await changeSection(section, clear: false, expected: expected)
    }

    @discardableResult
    public func clearSection(startMs: Int, endMs: Int, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await changeSection(.init(startMs: startMs, endMs: endMs, mode: .video), clear: true, expected: expected)
    }

    private func changeSection(_ section: CompositionSection, clear: Bool,
                               expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: clear ? "section-clear" : "section-set", expected: expected) {
            project, content throws(PipelineError) in
            guard section.isValid(durationMs: Int((content.duration * 1000).rounded())) else {
                throw .user("Invalid section range, placement, color or layer order.")
            }
            var result: [CompositionSection] = []
            for old in content.timeline.compositionSections {
                if old.endMs <= section.startMs || section.endMs <= old.startMs {
                    result.append(old)
                    continue
                }
                if old.startMs < section.startMs {
                    var left = old
                    left.endMs = section.startMs
                    result.append(left)
                }
                if old.endMs > section.endMs {
                    var right = old
                    right.startMs = section.endMs
                    result.append(right)
                }
            }
            if !clear { result.append(section) }
            project.compositionSections = result.isEmpty ? nil : result.sorted { $0.startMs < $1.startMs }
            return "Section \(section.startMs)–\(section.endMs) ms: \(clear ? "inherit" : section.mode.rawValue)"
        }
    }
}
