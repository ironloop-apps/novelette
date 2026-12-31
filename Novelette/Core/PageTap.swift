import Foundation

/// What a tap on a page does when something shows over it.
enum PageTap {
    /// What stands at the foot of the page.
    enum Card { case none, opening, end }

    struct Answer: Equatable {
        var closesCard = false
        /// `.chrome` shows the controls, or puts them away; nil: nothing more.
        var then: TapZones.Action?
    }

    /// In the middle, a tap with a card showing only puts the card away. At the sides it turns the page
    /// as well: after two days away the first tap would otherwise seem lost. Past the last page there is
    /// nothing to turn to but the same card.
    static func answer(_ zone: TapZones.Action, card: Card = .none, controls: Bool) -> Answer {
        guard card != .none else { return Answer(then: controls ? .chrome : zone) }
        let turns = zone == .previous || (zone == .next && card != .end)
        return Answer(closesCard: true, then: turns && !controls ? zone : nil)
    }

    /// Whether a tap on a picture waits, to see if it is the first of the two that open it. One that turns
    /// the page doesn't, in the outer quarters: the page would hang under every turn. A full-page picture
    /// opens by two taps nearer its middle, or held.
    static func waits(onPictureAt x: CGFloat, turns: Bool) -> Bool { !turns || (0.25...0.75).contains(x) }
}

/// What Escape puts away on a reader's page: one thing at a time, the reader itself last.
enum PageEscape {
    case words, look, card, close

    /// `words`: some are selected. `look`: the page is one only looked at, with a way back to the reader's own.
    static func first(words: Bool, look: Bool, card: Bool) -> PageEscape {
        words ? .words : look ? .look : card ? .card : .close
    }
}
