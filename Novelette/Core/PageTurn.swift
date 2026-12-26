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

    /// What the finger came down on, told as it does: a moment later the text has moved under it.
    enum Under {
        /// The page, with nothing over what it shows.
        case page
        /// Text scrolled down from its top, which a drag down scrolls back.
        case scrolledText
        /// Something of its own on the page, a card or a control.
        case other
    }

    /// Whether a drag over an open reader closes it. `system`: whether the system would let it. On the page
    /// that isn't asked, as its answer there depends on what the page is made of: a curl's own drag, or a
    /// text that has given a little already. `free`: the page has no other use for a drag down.
    /// A pointer's drag is for selecting words, which only shows once it is under way; it closes from
    /// the bar alone, as a window is held by its bar.
    static func begins(dx: Double, dy: Double, onBar: Bool, pointer: Bool, under: Under, system: Bool, free: @autoclosure () -> Bool) -> Bool {
        guard isDown(dx: dx, dy: dy) else { return false }
        if onBar { return true }
        guard !pointer, free() else { return false }
        switch under {
        case .page: return dx == 0 && dy == 0 ? system : true
        case .scrolledText: return false
        case .other: return system
        }
    }

    /// Let go of a popover dragged down: far enough on, or thrown; not when it was brought back up.
    static func commits(dy: Double, velocity: Double) -> Bool { velocity > 600 && dy > 20 || dy > 90 && velocity > -100 }
}

/// A drag down on the page, from its first movement on: it closes the reader by itself where the system's
/// own drag, which takes the page along with the finger, was kept from beginning.
struct UntakenDrag: Equatable {
    /// Longer than this on one spot is a hold, for the words under it.
    static let hold: TimeInterval = 0.45

    private var closes: Bool
    /// `begins`: as PageClose has it. `rested`: how long the finger lay still first.
    init(begins: Bool, rested: TimeInterval) { closes = begins && rested < Self.hold }

    /// The system has it: whether it closes or springs back is decided there.
    mutating func taken() { closes = false }

    /// Let go of: how far it has gone, and how fast it was going.
    func closes(dx: Double, dy: Double, velocity: Double) -> Bool {
        closes && PageClose.isDown(dx: dx, dy: dy) && PageClose.commits(dy: dy, velocity: velocity)
    }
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
