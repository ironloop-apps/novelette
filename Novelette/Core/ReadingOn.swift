import Foundation

/// Read on from what was only looked at (a page found, a chapter picked in the list): the one rule for a
/// novel's chapters and a book's sections, whether pages are turned or scrolled.
enum ReadingOn {
    /// To its end, and on into the very next one: that is reading, and the place is there now. The page left
    /// before is offered for a while, but only going back to it makes it the place again.
    static func counts(atEnd: Bool, intoNext: Bool, back: Bool = false) -> Bool { atEnd && intoNext && !back }

    /// How long the way back stands, in seconds.
    static let wayBack: TimeInterval = 20

    /// `chapter`: the one of the page left. `onShow`: it is still the one on show, so its name says nothing.
    static func backTitle(chapter: String?, onShow: Bool) -> String {
        guard !onShow, let chapter, !chapter.isEmpty else { return "Back to Your Page" }
        return "Back to \(chapter)"
    }
}
