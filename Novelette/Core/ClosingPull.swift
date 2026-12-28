import Foundation

/// A drag down from the top of a page that closes it: when it is one, and when letting go closes.
enum ClosingPull {
    /// Downwards, more than sideways, with everything under the finger already at its top.
    static func begins(velocity: CGPoint, atTop: Bool) -> Bool {
        atTop && velocity.y > 0 && velocity.y > abs(velocity.x)
    }

    /// Let go: far enough, or on its way fast. Pushed back up again, it stays.
    static func closes(moved: CGFloat, velocity: CGFloat, height: CGFloat) -> Bool {
        guard moved > 24, velocity > -100 else { return false }
        return moved > max(height * 0.18, 100) || flicked(velocity)
    }

    /// Fast enough to mean it, also where the page had been put back already.
    static func flicked(_ velocity: CGFloat) -> Bool { velocity > 700 }

    /// Where a list stands at its top, a point of rounding aside.
    static func atTop(offset: CGFloat, inset: CGFloat) -> Bool { offset <= 1 - inset }
}
