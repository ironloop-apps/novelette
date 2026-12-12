import Foundation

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

            // Any images in the block become their own blocks, in place, with the text
            // around them kept: image chapters often put many pictures in one container.
            if let html = block?.html, html.range(of: "<img", options: .caseInsensitive) != nil {
                for piece in splitImages(html) {
                    switch piece {
                    case .image(let src, let alt):
                        out.append(ReaderBlock(kind: .image(src: src, alt: alt), runs: []))
                    case .html(let fragment):
                        let runs = InlineHTML.trim(InlineHTML.parse(fragment))
                        if !runs.isEmpty { out.append(ReaderBlock(kind: .paragraph, runs: runs)) }
                    }
                }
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

    enum Piece: Equatable { case html(String), image(src: String, alt: String?) }

    private static let imgTag = try! NSRegularExpression(pattern: #"<img\b([^>]*?)/?>"#, options: [.caseInsensitive])

    /// Splits block markup at each `<img>`: the markup between images, and each image
    /// with an absolute http(s) source (protocol-relative ones become https).
    static func splitImages(_ html: String) -> [Piece] {
        var pieces: [Piece] = []
        var cursor = html.startIndex
        for m in imgTag.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let whole = Range(m.range, in: html), let attrsRange = Range(m.range(at: 1), in: html) else { continue }
            if cursor < whole.lowerBound { pieces.append(.html(String(html[cursor..<whole.lowerBound]))) }
            cursor = whole.upperBound
            let attrs = String(html[attrsRange])
            // Lazy-loading pages keep the real source in data-src and a placeholder (or nothing) in src.
            let lazy = attribute("data-src", in: attrs).flatMap { $0.isEmpty ? nil : $0 }
            guard var src = lazy ?? attribute("src", in: attrs) else { continue }
            src = InlineHTML.decodeEntities(src).trimmingCharacters(in: .whitespaces)
            if src.hasPrefix("//") { src = "https:" + src }
            guard src.lowercased().hasPrefix("http") else { continue }
            pieces.append(.image(src: src, alt: attribute("alt", in: attrs).map(InlineHTML.decodeEntities)))
        }
        if cursor < html.endIndex { pieces.append(.html(String(html[cursor...]))) }
        return pieces
    }

    private static func attribute(_ name: String, in attrs: String) -> String? {
        guard let r = try? NSRegularExpression(pattern: "(?:^|\\s)\(name)\\s*=\\s*([\"'])(.*?)\\1", options: [.caseInsensitive]),
              let m = r.firstMatch(in: attrs, range: NSRange(attrs.startIndex..., in: attrs)),
              let v = Range(m.range(at: 2), in: attrs) else { return nil }
        return String(attrs[v])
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
