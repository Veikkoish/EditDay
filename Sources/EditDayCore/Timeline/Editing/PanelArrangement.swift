import Foundation

/// A view the user opens from the top bar into the work area left of the preview.
/// To add one: a case here, its `home`, and its view in the app's `WorkPanel`.
public enum EditorPanel: String, Codable, CaseIterable, Sendable, Identifiable {
    case text, sources, graphics, blender, colors, mixer, agent
    public var id: String { rawValue }

    /// The slot it takes when both are in use. Text and what styles the picture share one, so footage stays at hand.
    public var home: PanelArrangement.Slot {
        switch self {
        case .text, .graphics, .blender, .colors, .mixer: .leading
        // The transcript stays beside the chat: that is what one talks about.
        case .sources, .agent: .trailing
        }
    }
}

/// Which panels are open. There are two slots, side by side or stacked:
/// - opening a panel fills a free slot, else replaces the one in its home slot and remembers it;
/// - closing it brings back what it replaced; the last open panel stays open.
public struct PanelArrangement: Codable, Equatable, Sendable {
    public enum Slot: String, Codable, CaseIterable, Sendable {
        case leading, trailing
        public var other: Slot { self == .leading ? .trailing : .leading }
    }

    public private(set) var leading: EditorPanel?
    public private(set) var trailing: EditorPanel?
    /// What the panel in each slot replaced.
    private var leadingBefore: EditorPanel?
    private var trailingBefore: EditorPanel?

    public init(leading: EditorPanel? = .text, trailing: EditorPanel? = .sources) {
        self.leading = leading
        self.trailing = trailing == leading ? nil : trailing
        if self.leading == nil, self.trailing == nil { self.leading = .text }
    }

    public var open: [EditorPanel] { [leading, trailing].compactMap { $0 } }
    public func isOpen(_ panel: EditorPanel) -> Bool { slot(of: panel) != nil }
    public func slot(of panel: EditorPanel) -> Slot? { leading == panel ? .leading : trailing == panel ? .trailing : nil }
    public func panel(in slot: Slot) -> EditorPanel? { slot == .leading ? leading : trailing }

    /// A click on the panel's button.
    public mutating func toggle(_ panel: EditorPanel) {
        if isOpen(panel) { close(panel) } else { show(panel) }
    }

    /// Opens `panel`, in `slot` if one is given. An open panel moves there, trading places with what it finds.
    public mutating func show(_ panel: EditorPanel, in slot: Slot? = nil) {
        if let now = self.slot(of: panel) {
            guard let slot, slot != now else { return }
            let other = self.panel(in: slot)
            put(panel, in: slot)
            put(other, in: now)
            (leadingBefore, trailingBefore) = (nil, nil)
            return
        }
        let free: Slot? = self.panel(in: panel.home) == nil ? panel.home : self.panel(in: panel.home.other) == nil ? panel.home.other : nil
        let target = slot ?? free ?? panel.home, old = self.panel(in: target)
        // Going back to what was there before is not a new step to undo.
        remember(before(target) == panel ? nil : old, in: target)
        put(panel, in: target)
    }

    public mutating func close(_ panel: EditorPanel) {
        guard let slot = slot(of: panel) else { return }
        if let old = before(slot), !isOpen(old) {
            put(old, in: slot)
        } else if self.panel(in: slot.other) != nil {
            put(nil, in: slot)
        } else {
            return
        }
        remember(nil, in: slot)
    }

    private func before(_ slot: Slot) -> EditorPanel? { slot == .leading ? leadingBefore : trailingBefore }
    private mutating func remember(_ panel: EditorPanel?, in slot: Slot) {
        if slot == .leading { leadingBefore = panel } else { trailingBefore = panel }
    }
    private mutating func put(_ panel: EditorPanel?, in slot: Slot) {
        if slot == .leading { leading = panel } else { trailing = panel }
    }
}
