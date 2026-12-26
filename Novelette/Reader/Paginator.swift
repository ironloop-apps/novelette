import UIKit

/// A chapter laid out into fixed-size pages with TextKit 1. Every page is a text
/// container on one shared layout manager, so the glyphs a page draws are exactly
/// the glyphs measured for it — no re-layout of substrings, no drift between
/// measuring and painting (the class of bug the old JS paginator kept hitting).
final class ChapterLayout {
    let chapterId: String
    let storage: NSTextStorage
    let layoutManager: NSLayoutManager
    let pageSize: CGSize
    private(set) var containers: [NSTextContainer] = []
    private(set) var characterRanges: [NSRange] = []

    var pageCount: Int { containers.count }
    var length: Int { storage.length }

    let pageBreak: ReaderSettings.PageBreak

    init(chapterId: String, text: NSAttributedString, pageSize: CGSize, pageBreak: ReaderSettings.PageBreak = .fill) {
        self.chapterId = chapterId
        self.pageSize = pageSize
        self.pageBreak = pageBreak
        storage = NSTextStorage(attributedString: text)
        WordGaps.fill(storage, width: pageSize.width)
        layoutManager = NSLayoutManager()
        layoutManager.usesFontLeading = true
        storage.addLayoutManager(layoutManager)
        paginate()
    }

    /// Takes the colours of `text`, the same chapter rendered in another theme. Lines
    /// don't move, so the pages stay as they are.
    func recolour(from text: NSAttributedString) { storage.takeColours(from: text) }

    private func paginate() {
        guard pageSize.width > 20, pageSize.height > 40 else { return }
        let totalGlyphs = layoutManager.numberOfGlyphs
        var guardCount = 0
        while guardCount < 4000 {
            guardCount += 1
            let container = NSTextContainer(size: pageSize)
            container.lineFragmentPadding = 0
            container.widthTracksTextView = false
            container.heightTracksTextView = false
            layoutManager.addTextContainer(container)
            var glyphs = layoutManager.glyphRange(for: container)
            if NSMaxRange(glyphs) < totalGlyphs, pageBreak != .fill, let cut = sentenceCut(container: container, glyphs: glyphs) {
                // End the page after a whole sentence; the rest flows to the next container.
                container.size = CGSize(width: pageSize.width, height: cut)
                glyphs = layoutManager.glyphRange(for: container)
            }
            if glyphs.length == 0 {
                // Nothing fit (e.g. an image taller than the page that TextKit refuses);
                // drop the empty container and stop rather than loop forever.
                layoutManager.removeTextContainer(at: layoutManager.textContainers.count - 1)
                break
            }
            containers.append(container)
            characterRanges.append(layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
            if NSMaxRange(glyphs) >= totalGlyphs { break }
        }
        if containers.isEmpty {
            // Empty chapter: keep one blank page so the reader always has something to show.
            let container = NSTextContainer(size: pageSize)
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            containers.append(container)
            characterRanges.append(NSRange(location: 0, length: 0))
        }
    }

    /// The height at which this page should end so it closes on a sentence, or nil to fill it.
    /// "Prefer" only gives up the bottom quarter of a page; "keep" gives up to two thirds.
    private func sentenceCut(container: NSTextContainer, glyphs: NSRange) -> CGFloat? {
        let text = storage.string as NSString
        let closers = "\"'”’)]»".unicodeScalars
        let enders = ".!?…\n\u{2028}".unicodeScalars
        // Lines that end a sentence, top to bottom, as (bottom edge, ends a sentence).
        var lines: [(maxY: CGFloat, ends: Bool)] = []
        // The full fragment rect, not the used rect: a paragraph's last line carries the
        // paragraph spacing, and a cut that excludes it pushes that line off the page.
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, lineGlyphs, _ in
            let chars = self.layoutManager.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
            var j = NSMaxRange(chars) - 1
            while j > chars.location, let c = UnicodeScalar(text.character(at: j)), c == " " || closers.contains(c) { j -= 1 }
            let ends = j >= chars.location && UnicodeScalar(text.character(at: j)).map { enders.contains($0) } == true
            lines.append((fragment.maxY, ends))
        }
        guard let last = lines.last, !last.ends else { return nil }
        let floor = pageSize.height * (pageBreak == .preferSentences ? 0.8 : 0.34)
        guard let cut = lines.dropLast().last(where: { $0.ends }), cut.maxY >= floor else { return nil }
        return cut.maxY.rounded(.up) + 0.5
    }

    /// Page containing a character offset (clamped).
    func page(containing offset: Int) -> Int {
        guard !characterRanges.isEmpty else { return 0 }
        let target = max(0, min(offset, max(length - 1, 0)))
        var lo = 0, hi = characterRanges.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if characterRanges[mid].location <= target { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func startOffset(ofPage page: Int) -> Int {
        guard characterRanges.indices.contains(page) else { return 0 }
        return characterRanges[page].location
    }

    /// The character drawn at a point of a page; nil in the margins and past a line's end.
    func character(at point: CGPoint, page: Int) -> Int? {
        guard containers.indices.contains(page), length > 0 else { return nil }
        let container = containers[page]
        let glyph = layoutManager.glyphIndex(for: point, in: container)
        guard NSLocationInRange(glyph, layoutManager.glyphRange(for: container)) else { return nil }
        // The nearest glyph is given for any point: it has to be under the finger, or nearly.
        let box = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard box.insetBy(dx: -8, dy: -6).contains(point) else { return nil }
        return layoutManager.characterIndexForGlyph(at: glyph)
    }

    /// The box around words on a page, in the page's own points.
    func box(of range: NSRange, page: Int) -> CGRect? {
        guard containers.indices.contains(page) else { return nil }
        let words = NSIntersectionRange(layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil), glyphRange(ofPage: page))
        return layoutManager.box(of: words, in: containers[page])
    }

    func glyphRange(ofPage page: Int) -> NSRange {
        guard containers.indices.contains(page) else { return NSRange(location: 0, length: 0) }
        return layoutManager.glyphRange(for: containers[page])
    }
}

extension NSLayoutManager {
    /// Around these glyphs line by line; nil where there are none.
    func box(of glyphs: NSRange, in container: NSTextContainer) -> CGRect? {
        guard glyphs.length > 0 else { return nil }
        var box = CGRect.null
        enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
            box = box.union(rect)
        }
        return box.isNull ? nil : box
    }
}

/// Draws one page of a `ChapterLayout`.
final class PageTextView: UIView {
    var layout: ChapterLayout? { didSet { setNeedsDisplay() } }
    var page = 0 { didSet { setNeedsDisplay() } }
    /// The words held, marked as a selection is.
    var marked: NSRange? { didSet { if marked != oldValue { setNeedsDisplay() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let layout else { return }
        let glyphs = layout.glyphRange(ofPage: page)
        guard glyphs.length > 0 else { return }
        layout.layoutManager.drawBackground(forGlyphRange: glyphs, at: .zero)
        if let marked, layout.containers.indices.contains(page) {
            tintColor.withAlphaComponent(0.28).setFill()
            let words = NSIntersectionRange(layout.layoutManager.glyphRange(forCharacterRange: marked, actualCharacterRange: nil), glyphs)
            layout.layoutManager.enumerateEnclosingRects(forGlyphRange: words, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                                         in: layout.containers[page]) { rect, _ in
                UIBezierPath(roundedRect: rect.insetBy(dx: -1, dy: 0), cornerRadius: 3).fill()
            }
        }
        layout.layoutManager.drawGlyphs(forGlyphRange: glyphs, at: .zero)
    }
}

extension NSTextStorage {
    /// Copies the colours of `text`, the same characters rendered in another theme,
    /// leaving fonts and paragraphs (and so every line break) alone.
    func takeColours(from text: NSAttributedString) {
        guard text.length == length else { return }
        let whole = NSRange(location: 0, length: length)
        let names: [NSAttributedString.Key] = [.foregroundColor, .backgroundColor, .underlineColor, .strikethroughColor]
        beginEditing()
        for name in names { removeAttribute(name, range: whole) }
        for name in names {
            text.enumerateAttribute(name, in: whole) { value, range, _ in
                if let value { addAttribute(name, value: value, range: range) }
            }
        }
        endEditing()
    }
}
