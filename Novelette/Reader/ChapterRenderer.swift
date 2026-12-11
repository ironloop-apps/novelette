import UIKit

/// One renderable block of a chapter, after normalising the wire format.
struct ReaderBlock: Equatable {
    enum Kind: Equatable { case paragraph, heading(Int), quote, pre, listItem, rule, image(src: String, alt: String?) }
    var kind: Kind
    var runs: [InlineRun]
}

struct InlineRun: Equatable {
    var text: String
    var bold = false
    var italic = false
    var strike = false
}

enum ChapterContent {
    /// Turns `contentParagraphs` + `contentBlocks` into reader blocks. The two arrays are
    /// index-aligned when both are present; emphasis is read from `html`, never from
    /// literal asterisks (those are prose the author typed).
    static func blocks(for chapter: ChapterDetail) -> [ReaderBlock] {
        let wire = chapter.contentBlocks ?? []
        let given = chapter.contentParagraphs ?? []
        let paragraphs = given.isEmpty ? wire.map(\.text) : given
        let aligned = wire.count == paragraphs.count
        var out: [ReaderBlock] = []
        let count = aligned ? wire.count : paragraphs.count
        var index = 0
        while index < count {
            let block = aligned ? wire[index] : nil
            let tag = (block?.tag ?? "p").lowercased()
            let raw = paragraphs[index]
            index += 1

            if let html = block?.html, let image = standaloneImage(html), raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append(ReaderBlock(kind: .image(src: image.src, alt: image.alt), runs: []))
                continue
            }
            if tag == "hr" { out.append(ReaderBlock(kind: .rule, runs: [])); continue }
            if tag == "pre" {
                let text = InlineHTML.decodeEntities(raw).trimmingCharacters(in: .newlines)
                if !text.isEmpty { out.append(ReaderBlock(kind: .pre, runs: [InlineRun(text: text)])) }
                continue
            }
            let runs: [InlineRun]
            if let html = block?.html, !html.isEmpty {
                runs = InlineHTML.parse(html)
            } else {
                runs = [InlineRun(text: InlineHTML.collapse(InlineHTML.decodeEntities(raw)))]
            }
            let trimmed = InlineHTML.trim(runs)
            if trimmed.isEmpty { continue }
            let kind: ReaderBlock.Kind
            switch tag {
            case "h1", "h2": kind = .heading(2)
            case "h3": kind = .heading(3)
            case "h4", "h5", "h6": kind = .heading(4)
            case "blockquote": kind = .quote
            case "li": kind = .listItem
            default: kind = .paragraph
            }
            out.append(ReaderBlock(kind: kind, runs: trimmed))
        }
        return fenceCodeBlocks(out)
    }

    /// Sources that paste Markdown fences (```) as separate paragraphs get them folded
    /// into a single preformatted block.
    static func fenceCodeBlocks(_ blocks: [ReaderBlock]) -> [ReaderBlock] {
        func isFence(_ b: ReaderBlock) -> Bool {
            guard case .paragraph = b.kind else { return false }
            let t = b.runs.map(\.text).joined().trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("```") && !t.dropFirst(3).contains("`") && !t.contains(" ")
        }
        var out: [ReaderBlock] = []
        var i = 0
        while i < blocks.count {
            if isFence(blocks[i]), let close = blocks[(i + 1)...].firstIndex(where: isFence) {
                let body = blocks[(i + 1)..<close].map { $0.runs.map(\.text).joined() }.joined(separator: "\n")
                if !body.isEmpty { out.append(ReaderBlock(kind: .pre, runs: [InlineRun(text: body)])) }
                i = close + 1
            } else {
                out.append(blocks[i]); i += 1
            }
        }
        return out
    }

    static func standaloneImage(_ html: String) -> (src: String, alt: String?)? {
        let pattern = #"^\s*<img\s+([^>]*?)/?>(?:\s|<br\s*/?>)*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let attrsRange = Range(m.range(at: 1), in: html) else { return nil }
        let attrs = String(html[attrsRange])
        func attr(_ name: String) -> String? {
            guard let r = try? NSRegularExpression(pattern: "\\b\(name)\\s*=\\s*([\"'])(.*?)\\1", options: [.caseInsensitive]),
                  let m = r.firstMatch(in: attrs, range: NSRange(attrs.startIndex..., in: attrs)),
                  let v = Range(m.range(at: 2), in: attrs) else { return nil }
            return String(attrs[v])
        }
        guard let src = attr("src"), src.lowercased().hasPrefix("http") else { return nil }
        return (InlineHTML.decodeEntities(src), attr("alt").map(InlineHTML.decodeEntities))
    }

    static func plainText(_ blocks: [ReaderBlock]) -> String {
        blocks.map { $0.runs.map(\.text).joined() }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

/// Parser for the backend's inline allowlist (`em`/`i`, `strong`/`b`, `s`/`del`, `br`).
/// Anything else is stripped to its text.
enum InlineHTML {
    static func parse(_ html: String) -> [InlineRun] {
        var runs: [InlineRun] = []
        var bold = 0, italic = 0, strike = 0
        var buffer = ""
        func flush() {
            guard !buffer.isEmpty else { return }
            let text = collapse(decodeEntities(buffer))
            buffer = ""
            guard !text.isEmpty else { return }
            let run = InlineRun(text: text, bold: bold > 0, italic: italic > 0, strike: strike > 0)
            if var last = runs.last, last.bold == run.bold, last.italic == run.italic, last.strike == run.strike {
                last.text += run.text; runs[runs.count - 1] = last
            } else { runs.append(run) }
        }
        var i = html.startIndex
        while i < html.endIndex {
            let c = html[i]
            if c == "<", let close = html[i...].firstIndex(of: ">") {
                let inner = html[html.index(after: i)..<close].trimmingCharacters(in: .whitespaces).lowercased()
                let closing = inner.hasPrefix("/")
                let name = inner.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }
                switch name {
                case "em", "i": flush(); italic += closing ? -1 : 1
                case "strong", "b": flush(); bold += closing ? -1 : 1
                case "s", "del", "strike": flush(); strike += closing ? -1 : 1
                case "br": flush(); runs.append(InlineRun(text: "\u{2028}", bold: false, italic: false, strike: false))
                default: break
                }
                bold = max(bold, 0); italic = max(italic, 0); strike = max(strike, 0)
                i = html.index(after: close)
            } else {
                buffer.append(c)
                i = html.index(after: i)
            }
        }
        flush()
        return runs
    }

    /// Collapse runs of whitespace (HTML semantics) but keep explicit line separators.
    static func collapse(_ s: String) -> String {
        var out = ""
        var lastSpace = false
        for ch in s {
            if ch == " " || ch == "\n" || ch == "\t" || ch == "\r" {
                if !lastSpace { out.append(" ") }
                lastSpace = true
            } else {
                out.append(ch); lastSpace = false
            }
        }
        return out
    }

    static func trim(_ runs: [InlineRun]) -> [InlineRun] {
        var r = runs
        while let first = r.first, first.text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{2028}"))).isEmpty { r.removeFirst() }
        while let last = r.last, last.text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{2028}"))).isEmpty { r.removeLast() }
        if !r.isEmpty {
            r[0].text = String(r[0].text.drop { $0 == " " })
            r[r.count - 1].text = String(r[r.count - 1].text.reversed().drop { $0 == " " }.reversed())
        }
        // Spaces hugging a forced line break read as a stray indent on the next line.
        for k in r.indices where r[k].text == "\u{2028}" {
            if k > 0 { r[k - 1].text = String(r[k - 1].text.reversed().drop { $0 == " " }.reversed()) }
            if k + 1 < r.count { r[k + 1].text = String(r[k + 1].text.drop { $0 == " " }) }
        }
        return r.filter { !$0.text.isEmpty }
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "hellip": "…", "mdash": "—", "ndash": "–", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
    ]

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let body = s[s.index(after: i)..<semi]
                var replacement: String?
                if body.hasPrefix("#x") || body.hasPrefix("#X") {
                    if let v = UInt32(body.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) { replacement = String(Character(u)) }
                } else if body.hasPrefix("#") {
                    if let v = UInt32(body.dropFirst()), let u = Unicode.Scalar(v) { replacement = String(Character(u)) }
                } else {
                    replacement = named[String(body)]
                }
                if let replacement {
                    out += replacement
                    i = s.index(after: semi)
                    continue
                }
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }
}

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
            out.append(render(block))
            out.append(NSAttributedString(string: "\n", attributes: baseAttributes(for: block)))
        }
        // No trailing newline: it would create an empty last page.
        if out.string.hasSuffix("\n") { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        if settings.letterSpacing != 0 {
            out.addAttribute(.kern, value: CGFloat(settings.letterSpacing), range: NSRange(location: 0, length: out.length))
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
        style.alignment = settings.justify ? .justified : .natural
        style.hyphenationFactor = settings.justify ? 0.25 : 0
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
