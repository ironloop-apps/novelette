import Foundation

/// The reader's bottom bar on a wide iPad: the chapter's buttons around where the reader is, at the
/// left, and the tools at the right, under the thumb.
enum ReaderBar {
    struct Fit: Equatable {
        /// "Previous Chapter" and "Next Chapter" in words; else their arrows.
        var words: Bool
        /// The most the readout between them may take.
        var readout: Double
    }

    private static let icon = 52.0
    private static let words = 310.0
    private static let edges = 84.0
    private static let slider = 420.0

    /// `text`: how much larger than usual the reader has the text.
    static func fit(width: Double, tools: Int, text: Double = 1) -> Fit {
        let left = width - edges - Double(tools) * icon
        let words = Self.words * max(text, 1)
        let inWords = left - words >= 240
        let room = left - (inWords ? words : icon * 2)
        return Fit(words: inWords, readout: min(max(room, 120), slider))
    }
}
