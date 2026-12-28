import Foundation

/// The rows a drag across a list has passed, from where it began to where it is.
enum SelectionRange {
    /// Both ends in either order, held to the rows there are now (the list can change under a finger, and
    /// shorter); nil when there are none.
    static func clamped(_ a: Int, _ b: Int, count: Int) -> ClosedRange<Int>? {
        guard count > 0 else { return nil }
        let low = min(max(min(a, b), 0), count - 1), high = min(max(max(a, b), 0), count - 1)
        return low...high
    }
}
