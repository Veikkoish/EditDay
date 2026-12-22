import EditDayCore

/// One item of a group drag: where it was and the track it stays on.
struct DragItem: Equatable {
    let target: PrecisionTarget
    let original: ClosedRange<Double>
    let lane: Int
}

extension TimelineDrag {
    /// How far the whole group has moved, in seconds.
    var delta: Double { proposed.lowerBound - original.lowerBound }

    /// The outlines to draw on one track: every group item there, or the single dragged item.
    func ghosts(lane: Int) -> [ClosedRange<Double>] {
        guard !group.isEmpty else { return lane == self.lane ? [proposed] : [] }
        return group.filter { $0.lane == lane }.map {
            ($0.original.lowerBound + delta)...($0.original.upperBound + delta)
        }
    }

    /// Moves the whole group so the dragged item starts at `start`. Tracks never change.
    mutating func moveGroup(toStart start: Double, frames: FrameGrid) {
        let delta = PrecisionGroup.clampedMove(start - original.lowerBound, starts: group.map(\.original.lowerBound))
        proposed = (original.lowerBound + delta)...(original.upperBound + delta)
        edit = abs(delta) < frames.seconds(1) / 2 ? nil : .moveMany(Set(group.map(\.target)), by: delta)
    }
}

extension TimelineModel {
    static var captionLane: Int { -200 }
    static var audioLane: Int { -300 }

    func dragLane(of target: PrecisionTarget) -> Int {
        switch target {
        case .picture: Self.pictureLane
        case .graphic(let id): lane(id)
        case .caption: Self.captionLane
        case .audio: Self.audioLane
        }
    }

    /// What a body drag on `target` moves together, or empty when it moves alone. Linked sound is left out
    /// because it follows its picture.
    func dragGroup(for target: PrecisionTarget) -> [DragItem] {
        let items = selection.dragTargets(from: target).compactMap { item in
            range(of: item).map { DragItem(target: item, original: $0, lane: dragLane(of: item)) }
        }
        return items.count > 1 && items.contains { $0.target == target } ? items : []
    }

    /// Seconds the running group drag moves this item, nil when it is not part of one.
    func groupDelta(of target: PrecisionTarget) -> Double? {
        guard let drag, drag.group.contains(where: { $0.target == target }) else { return nil }
        return drag.delta
    }
}
