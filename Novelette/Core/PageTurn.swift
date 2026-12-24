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
