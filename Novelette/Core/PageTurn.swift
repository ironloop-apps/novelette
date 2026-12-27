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

/// A finger on an open reader, followed from its touch itself and not by leave of the other recognisers: on
/// a busy page those can wait for each other until it has lifted. The system's own drag closes the reader
/// where it comes to it; where it doesn't, the page goes with the finger by this.
struct CloseDrag: Equatable {
    /// Longer than this on one spot is a hold, for the words under it.
    static let hold: TimeInterval = 0.45
    /// What a finger moves before it counts as moving.
    static let slop = 10.0
    /// How long the system has for beginning its own, and how far the finger is then.
    static let patience: TimeInterval = 0.08
    static let least = 28.0

    private enum Step: Equatable {
        case resting
        /// Meant to close, since when; the system may still take it.
        case down(TimeInterval)
        case followed
        case over
    }

    private var step = Step.resting
    private let touched: TimeInterval
    private var way = Spot(x: 0, y: 0, at: 0)
    private var recent: [Spot] = []

    private struct Spot: Equatable { var x: Double, y: Double, at: TimeInterval }

    /// `at`: the touch's own time, here and below. A busy app hears of it later.
    init(at touched: TimeInterval) { self.touched = touched }

    /// It is this drag's to close the reader, if anyone's.
    var counts: Bool {
        switch step {
        case .down, .followed: return true
        case .resting, .over: return false
        }
    }
    var follows: Bool { step == .followed }

    /// `dx`, `dy`: from where the finger came down. `now`: when this is heard. `begins`: whether a drag in
    /// that direction closes the reader; asked once, as the finger sets off.
    mutating func moved(dx: Double, dy: Double, at time: TimeInterval, now: TimeInterval, begins: (Double, Double) -> Bool) {
        way = Spot(x: dx, y: dy, at: time)
        recent = recent.filter { time - $0.at < 0.1 } + [way]
        guard step == .resting, (dx * dx + dy * dy).squareRoot() >= Self.slop else { return }
        step = time - touched < Self.hold && PageClose.isDown(dx: dx, dy: dy) && begins(dx, dy) ? .down(now) : .over
    }

    /// The system left it: from here on the page goes with the finger. True once.
    mutating func follow(now: TimeInterval) -> Bool {
        guard case .down(let since) = step, now - since >= Self.patience, way.y >= Self.least else { return false }
        step = .followed
        return true
    }

    /// The system has it, or another finger came: whether it closes or springs back is decided there.
    mutating func taken() { step = .over }

    /// Let go of: far enough on, or thrown.
    func closes(at time: TimeInterval) -> Bool {
        guard counts, PageClose.isDown(dx: way.x, dy: way.y) else { return false }
        let last = recent.filter { time - $0.at < 0.1 }
        let speed = last.first.map { way.at > $0.at ? (way.y - $0.y) / (way.at - $0.at) : 0 } ?? 0
        return PageClose.commits(dy: way.y, velocity: speed)
    }
}

/// Where a page is while a finger drags it down: a little smaller the further it goes, as the system's zoom
/// has it, and with the spot that was touched staying under the finger.
struct PagePull: Equatable {
    var scale = 1.0
    /// How far the page's middle has moved.
    var x = 0.0, y = 0.0

    /// `dx`, `dy`: how far the finger has gone since the page began to follow; `atX`, `atY`: where it then was.
    init(dx: Double, dy: Double, atX: Double, atY: Double, width: Double, height: Double) {
        // Above where it began there is nothing to pull it to.
        guard dy > 0, width > 0, height > 0 else { return }
        scale = 1 - 0.3 * min(1, dy / height)
        // Sideways no more than it has gone down: it doesn't jump as it leaves its place.
        x = max(-dy, min(dy, dx)) + (1 - scale) * (atX - width / 2)
        y = dy + (1 - scale) * (atY - height / 2)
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
