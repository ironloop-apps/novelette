import CoreText
import NaturalLanguage
import UIKit

/// Builds the attributed string the reader lays out. Pure function of content,
/// settings and palette, so pagination is reproducible.
struct ChapterRenderer {
    var settings: ReaderSettings
    var palette: ReaderPalette
    var contentWidth: CGFloat
    /// Images already fetched, keyed by source URL.
    var images: [String: UIImage] = [:]

    func render(title: String, blocks: [ReaderBlock]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let size = CGFloat(settings.fontSize)

        let titleStyle = NSMutableParagraphStyle()
        titleStyle.alignment = .left
        titleStyle.lineHeightMultiple = 1.15
        titleStyle.paragraphSpacing = size * 1.4
        out.append(NSAttributedString(string: title + "\n", attributes: [
            .font: settings.uiFont(size: size * 1.5, bold: true),
            .foregroundColor: palette.text,
            .paragraphStyle: titleStyle,
        ]))

        for (i, block) in blocks.enumerated() {
            if i == 0, case .heading = block.kind,
               block.runs.map(\.text).joined().caseInsensitiveCompare(title) == .orderedSame {
                continue // the chapter already carries its title
            }
            let start = out.length
            out.append(render(block))
            if settings.justify, block.kind.isProse {
                out.addAttribute(.fillsLines, value: true, range: NSRange(location: start, length: out.length - start))
            }
            out.append(NSAttributedString(string: "\n", attributes: baseAttributes(for: block)))
        }
        // No trailing newline: it would create an empty last page.
        if out.string.hasSuffix("\n") { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        if settings.letterSpacing != 0 {
            out.addAttribute(.kern, value: CGFloat(settings.letterSpacing), range: NSRange(location: 0, length: out.length))
        }
        // Words are broken by the rules of the text's language, not the device's.
        if settings.justify, let language = NLLanguageRecognizer.dominantLanguage(for: String(out.string.prefix(2000))) {
            out.addAttribute(NSAttributedString.Key(kCTLanguageAttributeName as String), value: language.rawValue, range: NSRange(location: 0, length: out.length))
        }
        return out
    }

    private func paragraphStyle(for kind: ReaderBlock.Kind) -> NSMutableParagraphStyle {
        let size = CGFloat(settings.fontSize)
        let style = NSMutableParagraphStyle()
        // A fixed line height of size × spacing. `lineHeightMultiple` would multiply the
        // font's own (tall, for Literata) line height and roughly double the spacing.
        func fixed(_ height: CGFloat) { style.minimumLineHeight = height; style.maximumLineHeight = height }
        fixed(size * CGFloat(settings.lineSpacing))
        style.paragraphSpacing = size * CGFloat(settings.paragraphSpacing)
        // Never `.justified`, which spreads the letters of a loose line: `WordGaps` fills the lines.
        style.alignment = .natural
        style.hyphenationFactor = settings.justify ? 1 : 0
        switch kind {
        case .heading(let level):
            style.alignment = .left
            style.hyphenationFactor = 0
            fixed(size * (level == 2 ? 1.3 : (level == 3 ? 1.18 : 1.08)) * 1.25)
            style.paragraphSpacingBefore = size * 0.6
        case .quote, .listItem:
            style.firstLineHeadIndent = size
            style.headIndent = size
        case .pre:
            style.alignment = .left
            style.hyphenationFactor = 0
            fixed(size * 0.82 * 1.4)
            style.lineBreakMode = .byCharWrapping
        case .rule, .image:
            style.alignment = .center
            style.hyphenationFactor = 0
            style.minimumLineHeight = 0
            style.maximumLineHeight = 0 // images keep their own height
        case .paragraph:
            break
        }
        return style
    }

    private func baseAttributes(for block: ReaderBlock) -> [NSAttributedString.Key: Any] {
        [.font: settings.uiFont(), .foregroundColor: palette.text, .paragraphStyle: paragraphStyle(for: block.kind)]
    }

    private func render(_ block: ReaderBlock) -> NSAttributedString {
        let size = CGFloat(settings.fontSize)
        let style = paragraphStyle(for: block.kind)
        switch block.kind {
        case .rule:
            return NSAttributedString(string: "⁂", attributes: [.font: settings.uiFont(), .foregroundColor: palette.secondary, .paragraphStyle: style])
        case .image(let src, let alt):
            if let image = images[src] {
                let attachment = NSTextAttachment()
                attachment.image = image
                let maxW = contentWidth
                let scale = min(1, maxW / max(image.size.width, 1))
                attachment.bounds = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
                let s = NSMutableAttributedString(attachment: attachment)
                s.addAttributes([.paragraphStyle: style], range: NSRange(location: 0, length: s.length))
                return s
            }
            return NSAttributedString(string: "[\(alt?.isEmpty == false ? alt! : "Image")]", attributes: [
                .font: settings.uiFont(size: size * 0.85, italic: true), .foregroundColor: palette.secondary, .paragraphStyle: style,
            ])
        case .pre:
            let text = block.runs.map(\.text).joined()
            return NSAttributedString(string: text.replacingOccurrences(of: "\n", with: "\u{2028}"), attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: size * 0.82, weight: .regular),
                .foregroundColor: palette.text, .backgroundColor: palette.element, .paragraphStyle: style,
            ])
        default:
            let s = NSMutableAttributedString()
            var headingScale: CGFloat = 1
            var forceBold = false
            var forceItalic = false
            if case .heading(let level) = block.kind {
                headingScale = level == 2 ? 1.3 : (level == 3 ? 1.18 : 1.08)
                forceBold = true
            }
            if case .quote = block.kind { forceItalic = true }
            let prefix: String = { if case .listItem = block.kind { return "•\u{00A0}" }; return "" }()
            if !prefix.isEmpty {
                s.append(NSAttributedString(string: prefix, attributes: [.font: settings.uiFont(), .foregroundColor: palette.secondary, .paragraphStyle: style]))
            }
            for run in block.runs {
                // A forced quote line inside italic text flips back to roman, as in print.
                let italic = forceItalic ? !run.italic : run.italic
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: settings.uiFont(size: size * headingScale, bold: forceBold || run.bold, italic: italic),
                    .foregroundColor: palette.text,
                    .paragraphStyle: style,
                ]
                if run.strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                s.append(NSAttributedString(string: run.text, attributes: attrs))
            }
            return s
        }
    }
}

private extension ReaderBlock.Kind {
    var isProse: Bool {
        switch self {
        case .paragraph, .quote, .listItem: return true
        case .heading, .pre, .rule, .image: return false
        }
    }
}
