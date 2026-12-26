import Foundation

/// How a book's and a novel's own page is laid out on a wide screen. One rule for both, so the two
/// stay siblings: the cover with the title and the buttons beside it, and what there is to read about
/// it next to those where the window is wide enough, under them where it isn't.
enum PageShape {
    /// The gap between the two halves.
    static let gap: Double = 44
    /// A half narrower than this has no room for a large cover and two buttons beside it.
    static let half: Double = 520
    /// Running text gets no wider than this at the standard text size: about 95 letters to a line.
    static let line: Double = 760

    /// Whether the text goes beside the cover. `width` is what lies between the page's margins;
    /// `scale` how much larger than standard the reader has the text.
    static func besides(width: Double, scale: Double, hasText: Bool) -> Bool {
        hasText && width >= half * 2 * max(1, scale) + gap
    }

    /// The least a map keeps beside the card of whoever is chosen on it.
    static let map: Double = 520

    /// Whether that card goes beside the map; on less it lies over its foot, as on iPhone.
    static func cardBeside(width: Double, card: Double) -> Bool { width - card >= map }

    /// How wide running text is set where it has the page's width to itself.
    static func text(width: Double, scale: Double) -> Double {
        min(width, line * max(1, scale))
    }
}
