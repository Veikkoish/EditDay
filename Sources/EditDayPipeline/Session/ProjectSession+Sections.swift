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

    @discardableResult
    public func cutoutWholeVideo(expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "cutout-all", expected: expected) { project, content throws(PipelineError) in
            let end = Int((content.duration * 1000).rounded())
            guard end > 0 else { throw .user("Import footage before applying cutout.") }
            var sections: [CompositionSection] = []
            var cursor = 0
            for var section in content.timeline.compositionSections.sorted(by: { $0.startMs < $1.startMs }) {
                if cursor < section.startMs {
                    sections.append(.init(startMs: cursor, endMs: section.startMs, mode: .cutout))
                }
                section.mode = .cutout
                sections.append(section)
                cursor = section.endMs
            }
            if cursor < end { sections.append(.init(startMs: cursor, endMs: end, mode: .cutout)) }
            project.compositionSections = sections
            return "Applied cutout to the whole video"
        }
    }

    /// Cuts the speaker out of the background between two times, or shows the picture as recorded there.
    @discardableResult
    public func setBackground(cutout: Bool, startMs: Int, endMs: Int, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "background", expected: expected) { project, content throws(PipelineError) in
            let end = min(endMs, Int((content.duration * 1000).rounded()))
            guard startMs >= 0, startMs < end else { throw .user("Import footage first.") }
            let sections = PictureBackground.setting(cutout: cutout, in: startMs..<end, of: content.timeline.compositionSections,
                                                     cutoutLayout: project.layout == .cutout)
            project.compositionSections = sections.isEmpty ? nil : sections
            return "Background \(startMs)–\(end) ms: \(cutout ? "cutout" : "as recorded")"
        }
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
