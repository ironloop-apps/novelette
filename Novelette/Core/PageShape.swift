import Foundation

/// What the app's window has room for: its real width and the reader's text size decide, not the kind of
/// device. Half an iPad's screen still counts as "regular" to the system, with room for hardly more than a phone.
struct PageRoom: Hashable, Sendable {
    /// The window's; 0 on an iPhone, which has a layout of its own.
    var width: Double
    /// How much larger than standard the reader has the text.
    var scale: Double

    /// A large cover with the title and the buttons beside it.
    var wide: Bool { width - PageShape.margin * 2 - PageShape.cover >= PageShape.title * max(1, scale) }

    /// What there is to read has a half of its own.
    func besides(hasText: Bool) -> Bool { wide && PageShape.besides(width: width - PageShape.margin * 2, scale: scale, hasText: hasText) }

    /// Whether an iPad's window is wider than a phone: larger covers, and columns in place of one list.
    static func roomy(_ width: Double) -> Bool { width >= 600 }
}

/// How a book's and a novel's own page is laid out on a wide screen. One rule for both, so the two
/// stay siblings: the cover with the title and the buttons beside it, and what there is to read about
/// it next to those where the window is wide enough, under the buttons and beside the cover where it isn't.
enum PageShape {
    static let margin: Double = 20
    /// The large cover and the gap to the title.
    static let cover: Double = 248
    /// The title and two buttons need this much at the standard text size.
    static let title: Double = 360
    /// The gap between the two halves.
    static let gap: Double = 44
    /// A half narrower than this has no room for a large cover and two buttons beside it.
    static let half: Double = 520

    /// Whether the text goes beside the cover. `width` is what lies between the page's margins;
    /// `scale` how much larger than standard the reader has the text.
    static func besides(width: Double, scale: Double, hasText: Bool) -> Bool {
        hasText && width >= half * 2 * max(1, scale) + gap
    }

    /// Upright, under the cover: what the description gets of `width`, and what is said of the book beside it.
    /// 0 for the second where they go one under the other.
    static func columns(width: Double, scale: Double, both: Bool) -> (first: Double, second: Double) {
        let gap = 32.0
        guard both, width >= 700 * max(1, scale) else { return (width, 0) }
        let first = ((width - gap) * 0.58).rounded()
        return (first, width - gap - first)
    }

    /// The least a map keeps beside the card of whoever is chosen on it.
    static let map: Double = 520

    /// Whether that card goes beside the map; on less it lies over its foot, as on iPhone.
    static func cardBeside(width: Double, card: Double) -> Bool { width - card >= map }
}
