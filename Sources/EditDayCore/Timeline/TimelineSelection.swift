import Foundation

/// What is selected on the timeline: a set of targets across all lanes plus the primary one the inspector shows.
/// Pure value logic; the app only stores and renders it.
public struct TimelineSelection: Equatable, Sendable {
    public private(set) var targets: Set<PrecisionTarget>
    public internal(set) var primary: PrecisionTarget?

    public init() {
        targets = []
        primary = nil
    }

    public init(_ target: PrecisionTarget?) {
        targets = target.map { [$0] } ?? []
        primary = target
    }

    public var isEmpty: Bool { targets.isEmpty }
    public var count: Int { targets.count }
    public func contains(_ target: PrecisionTarget) -> Bool { targets.contains(target) }

    /// Ids of the selected picture clips.
    public var pictureIDs: Set<String> {
        Set(targets.compactMap { if case .picture(let id) = $0 { id } else { nil } })
    }

    /// What a drag that starts on `target` moves: the whole selection when it is part of it, else only that item.
    public func dragTargets(from target: PrecisionTarget) -> Set<PrecisionTarget> {
        targets.contains(target) ? targets : [target]
    }

    /// Plain click: exactly this target, or nothing.
    public mutating func select(_ target: PrecisionTarget?) {
        self = TimelineSelection(target)
    }

    /// ⌘-click: add or remove one target in any lane. The toggled target becomes primary when added.
    public mutating func toggle(_ target: PrecisionTarget) {
        if targets.remove(target) != nil {
            if primary == target { primary = Self.first(of: targets) }
        } else {
            targets.insert(target)
            primary = target
        }
    }

    /// ⇧-click: select every target of the lane between the primary and `target`, inclusive.
    /// `lane` lists the lane's targets in time order. Without a primary in that lane this is a plain select.
    public mutating func extend(to target: PrecisionTarget, in lane: [PrecisionTarget]) {
        guard let to = lane.firstIndex(of: target) else { return }
        guard let primary, let from = lane.firstIndex(of: primary) else {
            select(target)
            return
        }
        targets.formUnion(lane[min(from, to)...max(from, to)])
        self.primary = target
    }

    public mutating func clear() { self = TimelineSelection() }

    /// Keeps only the targets that still exist after a content reload. A lost primary falls back to a remaining one.
    public func surviving(ids alive: Set<PrecisionTarget>) -> TimelineSelection {
        var out = self
        out.targets.formIntersection(alive)
        if let p = out.primary, !out.targets.contains(p) { out.primary = Self.first(of: out.targets) }
        return out
    }

    private static func first(of targets: Set<PrecisionTarget>) -> PrecisionTarget? {
        targets.min { "\($0)" < "\($1)" }
    }
}
