import Foundation

/// Which word a finger is on, and the sentence around it, in a chapter's text. Foundation-only, for
/// the unit tests. Offsets are UTF-16, as text layout has them.
enum WordPick {
    private static func isWord(_ unit: unichar) -> Bool {
        // Half of a character beyond the first plane: letters of some scripts, and never a space.
        if (0xD800...0xDFFF).contains(unit) { return true }
        guard let scalar = UnicodeScalar(unit) else { return false }
        return CharacterSet.alphanumerics.contains(scalar) || scalar == "\u{00AD}"
    }

    private static func joins(_ unit: unichar) -> Bool { unit == 0x27 || unit == 0x2019 }

    /// The word at a character: letters and digits, with an apostrophe inside it. Nil on a space,
    /// a mark or a picture.
    static func range(in text: NSString, at index: Int) -> NSRange? {
        guard index >= 0, index < text.length else { return nil }
        func part(_ i: Int) -> Bool {
            guard i >= 0, i < text.length else { return false }
            let unit = text.character(at: i)
            if isWord(unit) { return true }
            return joins(unit) && i > 0 && i + 1 < text.length && isWord(text.character(at: i - 1)) && isWord(text.character(at: i + 1))
        }
        guard part(index) else { return nil }
        var start = index, end = index + 1
        while part(start - 1) { start -= 1 }
        while part(end) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    /// From the word held to the one the finger has gone on to, both whole. Between words it stays
    /// at what was marked by then, `marked`.
    static func range(in text: NSString, from held: NSRange, marked: NSRange, to index: Int) -> NSRange {
        guard let other = range(in: text, at: index) else { return marked }
        return NSUnionRange(held, other)
    }

    /// The words themselves: without the hyphens a line may break at.
    static func words(in text: NSString, _ range: NSRange) -> String {
        text.substring(with: range).replacingOccurrences(of: "\u{00AD}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The sentence a word stands in, no further than its paragraph.
    static func sentence(in text: NSString, around range: NSRange) -> String {
        guard range.location >= 0, NSMaxRange(range) <= text.length else { return "" }
        func ends(_ i: Int) -> Bool { [0x2E, 0x21, 0x3F, 0x2026, 0x3002, 0xFF01, 0xFF1F].contains(text.character(at: i)) }
        func breaks(_ i: Int) -> Bool { [0x0A, 0x0D, 0x2028, 0x2029, 0xFFFC].contains(text.character(at: i)) }
        /// Quotation marks and brackets closed after the full stop belong to the sentence.
        func closes(_ i: Int) -> Bool { [0x22, 0x27, 0x201D, 0x2019, 0x29, 0x5D, 0x300D].contains(text.character(at: i)) }
        /// "3.14", "e.g.x": a stop with more right after it ends nothing.
        func isEnd(_ i: Int) -> Bool {
            guard ends(i) else { return false }
            var j = i + 1
            while j < text.length, ends(j) || closes(j) { j += 1 }
            return j >= text.length || breaks(j) || !isWord(text.character(at: j)) || text.character(at: i) > 0x2FFF
        }
        var start = range.location
        while start > 0, !breaks(start - 1), !isEnd(start - 1) { start -= 1 }
        while start < range.location, closes(start) || ends(start) { start += 1 }
        var end = NSMaxRange(range)
        while end < text.length, !breaks(end) {
            if isEnd(end) {
                end += 1
                while end < text.length, ends(end) || closes(end) { end += 1 }
                break
            }
            end += 1
        }
        return words(in: text, NSRange(location: start, length: end - start))
    }
}
