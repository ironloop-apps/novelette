import Foundation

/// When a dragged page turns as the finger lifts, and when it falls back: for every reader and
/// every style of turn, also where nothing is drawn yet of the page it would turn to.
enum PageTurn {
    /// `dx`: how far the finger has gone; `velocity`: its speed in points a second; both as on
    /// screen. `toLeft`: whether this turn is a drag to the left.
    static func commits(dx: Double, velocity: Double, width: Double, toLeft: Bool) -> Bool {
        let sign: Double = toLeft ? -1 : 1
        let progress = max(0, sign * dx) / max(width, 1), along = sign * velocity
        return along > 300 || (progress > 0.4 && along > -300)
    }
}

/// Whether a drag on a page closes the reader. The page turns take those that go mostly sideways;
/// between the two lies a slant that is neither, so that a careless turn doesn't close anything.
enum PageClose {
    /// The finger's direction as it sets off, `dy` positive downward. One that has none (a pinch) is
    /// for the system to judge.
    static func isDown(dx: Double, dy: Double) -> Bool {
        if dx == 0, dy == 0 { return true }
        return dy > 0 && dy > abs(dx) * 1.2
    }

    /// Whether a drag over an open reader closes it. `free`: what is under it has no use for a drag down.
    /// A pointer's drag is for selecting words, which only shows once it is under way; it closes from
    /// the bar alone, as a window is held by its bar.
    static func begins(dx: Double, dy: Double, onBar: Bool, pointer: Bool, free: @autoclosure () -> Bool) -> Bool {
        guard isDown(dx: dx, dy: dy) else { return false }
        return onBar || !pointer && free()
    }

    /// Let go of a popover dragged down: far enough on, or thrown; not when it was brought back up.
    static func commits(dy: Double, velocity: Double) -> Bool { velocity > 600 && dy > 20 || dy > 90 && velocity > -100 }
}

/// A page turn is told only once it has settled, a moment after it was made: closing the reader in
/// between must not lose it. Anything else told by a reader that has closed is its page being taken
/// apart, or could be written over a later opening's place.
struct TurnReports: Equatable {
    private var untold = false
    private var closedAt: Date?

    /// A page was turned; where to comes next.
    mutating func turned() { untold = true }
    mutating func closed(at now: Date = Date()) { closedAt = now }

    /// The page on show, told now: whether it counts as the reader's place.
    mutating func counts(at now: Date = Date()) -> Bool {
        defer { untold = false }
        guard let closedAt else { return true }
        return untold && now.timeIntervalSince(closedAt) < 1
    }
}

/// Turns asked for while a page is still turning: each tap is a page, however quick.
struct PendingTurns: Equatable {
    /// Pages still to turn, forward when positive. A tap back takes back one forward.
    private(set) var pages = 0
    var isEmpty: Bool { pages == 0 }

    mutating func add(forward: Bool) { pages += forward ? 1 : -1 }

    /// The next turn to make, true for forward.
    mutating func next() -> Bool? {
        guard pages != 0 else { return nil }
        let forward = pages > 0
        pages -= forward ? 1 : -1
        return forward
    }

    mutating func clear() { pages = 0 }
}
