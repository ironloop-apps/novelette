import CoreText
import UIKit

extension NSAttributedString.Key {
    /// On text whose lines are to reach the right edge.
    static let fillsLines = NSAttributedString.Key("nv.fillsLines")
}

/// Justifies by widening the spaces of each line and nothing else. The paragraphs themselves are
/// ragged, so the letters of a word can't be spread; no character is added, so every offset holds.
enum WordGaps {
    /// For text about to be laid out `width` wide, without any line padding. Not twice on the same text.
    static func fill(_ text: NSTextStorage, width: CGFloat) {
        let whole = NSRange(location: 0, length: text.length)
        var any = false
        text.enumerateAttribute(.fillsLines, in: whole) { value, _, stop in
            if value != nil { any = true; stop.pointee = true }
        }
        guard any, width > 20 else { return }

        // Laid out once to see where the lines break. Hyphenating wherever it is possible (factor
        // 1) breaks them at the same places again once they are full.
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        text.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        let string = text.string as NSString
        var wider: [(space: Int, kern: CGFloat)] = []
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, _, _, glyphs, _ in
            let line = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            wider += gaps(in: line, of: text, string: string, width: width)
        }
        text.removeLayoutManager(manager)

        text.beginEditing()
        for gap in wider { text.addAttribute(.kern, value: gap.kern, range: NSRange(location: gap.space, length: 1)) }
        text.endEditing()
    }

    private static let space = unichar(32)

    private static func gaps(in line: NSRange, of text: NSTextStorage, string: NSString, width: CGFloat) -> [(space: Int, kern: CGFloat)] {
        let end = NSMaxRange(line)
        // The last line of a paragraph, or one broken on purpose, stays as it is.
        guard line.length > 1, end < string.length, text.attribute(.fillsLines, at: line.location, effectiveRange: nil) != nil,
              !isBreak(string.character(at: end - 1)) else { return [] }
        var first = line.location, last = end - 1
        while last > first, string.character(at: last) == space { last -= 1 }
        while first < last, string.character(at: first) == space { first += 1 }
        let spaces = (first...last).filter { string.character(at: $0) == space }
        guard !spaces.isEmpty else { return [] }

        // Measured with the spaces set apart as they will be, since that ends any kerning across them.
        let words = NSMutableAttributedString(attributedString: text.attributedSubstring(from: NSRange(location: first, length: last - first + 1)))
        func kern(_ at: Int) -> CGFloat { (text.attribute(.kern, at: at, effectiveRange: nil) as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0 }
        for at in spaces { words.addAttribute(.kern, value: kern(at) + 0.01, range: NSRange(location: at - first, length: 1)) }
        var used = length(words)
        let attributes = text.attributes(at: last, effectiveRange: nil)
        if last == end - 1, breaksAWord(string.character(at: last), string.character(at: end)) {
            used += max(length(NSAttributedString(string: "-", attributes: attributes)), length(NSAttributedString(string: "\u{2010}", attributes: attributes)))
        }
        var available = width
        if let style = attributes[.paragraphStyle] as? NSParagraphStyle {
            let opens = line.location == 0 || string.character(at: line.location - 1) == 10
            available -= opens ? style.firstLineHeadIndent : style.headIndent
        }
        let size = (attributes[.font] as? UIFont)?.pointSize ?? 17
        guard let extra = LineFill.extra(used: used, available: available, gaps: spaces.count, fontSize: size) else { return [] }
        return spaces.map { ($0, kern($0) + extra) }
    }

    private static func length(_ text: NSAttributedString) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil))
    }

    private static func isBreak(_ c: unichar) -> Bool { c == 10 || c == 13 || c == 0x2028 || c == 0x2029 }

    /// The line ends inside a word, so a hyphen is drawn after it.
    private static func breaksAWord(_ last: unichar, _ next: unichar) -> Bool {
        func isLetter(_ c: unichar) -> Bool { UnicodeScalar(c).map(CharacterSet.letters.contains) ?? false }
        return last == 0xAD || (isLetter(last) && isLetter(next))
    }
}
