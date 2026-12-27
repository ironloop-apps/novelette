import Foundation

/// How the Library's covers and rows make room for larger text. `large`: one of the accessibility sizes.
enum CoverRules {
    /// As many covers as fit at a width. With large text there are fewer, wider ones, or a title over
    /// one would be cut after its first word.
    static func columns(width: CGFloat, ideal: CGFloat, large: Bool) -> Int {
        max(1, Int((width / (large ? ideal * 1.5 : ideal)).rounded(.down)))
    }

    static func titleLines(large: Bool) -> Int { large ? 3 : 2 }
    static func detailLines(large: Bool) -> Int { large ? 3 : 1 }

    /// The List layout's second line. With large text its parts are under each other: a line that broke
    /// between them began with the dot.
    static func detail(_ text: String?, large: Bool) -> String? {
        large ? text?.replacingOccurrences(of: separator, with: "\n") : text
    }
    static let separator = " · "

    /// The List layout's row: its cover's height, or the most its text needs. `title` and `detail` are the
    /// heights of one line of each.
    static func rowHeight(title: CGFloat, detail: CGFloat, large: Bool) -> CGFloat {
        let text = title * CGFloat(titleLines(large: large)) + detail * CGFloat(detailLines(large: large)) + textGap + rowInset * 2
        return max(coverHeight, text.rounded(.up))
    }

    static let coverHeight: CGFloat = 96
    static let textGap: CGFloat = 4
    /// Kept free above and below a row's text.
    static let rowInset: CGFloat = 4

    /// What a badge says; nil for none.
    static func badge(_ count: Int?) -> String? {
        guard let count, count > 0 else { return nil }
        return count > 99 ? "99+" : "\(count)"
    }

    /// A badge around its text: round for one digit.
    static func badgeSize(text: CGSize) -> CGSize {
        let height = max(20, (text.height + 5).rounded(.up))
        return CGSize(width: max(height, (text.width + 12).rounded(.up)), height: height)
    }
}
