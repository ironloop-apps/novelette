import Foundation

// A book's chapters as its contents list them. Publishers cut a chapter into several files, or put
// many chapters into one; readers know only the contents. Foundation-only, for the unit tests.

/// Where on the page's own section the chapter on screen lies, as the page reports it. Pages count
/// from the section's first, which is 0.
struct ChapterReport: Equatable {
    /// The chapter that starts in this section and has the page; nil when it began in an earlier one.
    var mark: Int?
    var page = 0
    /// The chapter's pages in this section: the first, and the one after the last.
    var from = 0
    var to = 1
    /// The section's pages: all, before its first chapter begins, and from where its last one does.
    var count = 1
    var lead = 1
    var tail = 1
    /// The chapter's last page, or the end of its text when scrolling, is on screen, as far as
    /// this section goes.
    var last = false
}

struct BookChapters: Equatable {
    struct Mark: Equatable {
        /// The contents entry's id.
        var id: String
        var title: String
        /// Which part of the spine it starts in, and where there.
        var section: Int
        var resource: String
        var fragment: String?
    }

    /// In reading order.
    let marks: [Mark]
    private let sections: Int

    /// `atTop`: whether a spot (resource, fragment) is the very beginning of its section, as the
    /// contents of many books name every chapter's heading rather than its file.
    init(navigation: [PublicationNavigationItem] = [], order: [(id: String, title: String?)] = [],
         atTop: (String, String) -> Bool = { _, _ in false }) {
        sections = order.count
        let index = Dictionary(order.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        var found: [Mark] = []
        // Where each spot is in `found`, and how deep in the contents its entry lies.
        var seen: [String: (at: Int, depth: Int)] = [:]
        func collect(_ list: [PublicationNavigationItem], depth: Int = 0) {
            for item in list {
                if let resource = item.resourceId, let section = index[resource] {
                    let fragment = item.fragment.flatMap { $0.isEmpty || atTop(resource, $0) ? nil : $0 }
                    let mark = Mark(id: item.id, title: item.title, section: section, resource: resource, fragment: fragment)
                    let spot = resource + "#" + (fragment ?? "")
                    // "Part One" and "Chapter 1" at the very same spot are one place, and the
                    // chapter is what is being read there.
                    if let known = seen[spot] {
                        if depth > known.depth { found[known.at] = mark; seen[spot] = (known.at, depth) }
                    } else {
                        seen[spot] = (found.count, depth)
                        found.append(mark)
                    }
                }
                collect(item.children ?? [], depth: depth + 1)
            }
        }
        collect(navigation)
        if found.isEmpty {
            found = order.enumerated().map { Mark(id: $1.id, title: $1.title ?? "Chapter \($0 + 1)", section: $0, resource: $1.id, fragment: nil) }
        }
        marks = found.enumerated().sorted { ($0.element.section, $0.offset) < ($1.element.section, $1.offset) }.map(\.element)
    }

    /// The contents entry of a saved place: the one it was saved with, where that chapter reaches
    /// into its section (a section can hold several), otherwise the section's own.
    func entry(saved: String?, section: Int) -> String? {
        if let saved, let i = marks.firstIndex(where: { $0.id == saved }),
           marks[i].section == section || i == marks.lastIndex(where: { $0.section < section }) { return saved }
        return chapter(section: section).map { marks[$0].id }
    }

    /// Whether nothing to read comes before the element with this id.
    static func isAtTop(_ fragment: String, of html: String) -> Bool {
        let found = ["id=\"\(fragment)\"", "id='\(fragment)'", "name=\"\(fragment)\""].compactMap { html.range(of: $0)?.lowerBound }.min()
        guard let found, let tag = html[..<found].lastIndex(of: "<") else { return false }
        let before = html[..<tag]
        if before.contains("<img") || before.contains("<svg") || before.contains("<image") { return false }
        return before.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: "").allSatisfy(\.isWhitespace)
    }

    /// The chapter of a section when the page hasn't said: the first to start in it, or the one
    /// running on from before.
    func chapter(section: Int) -> Int? {
        marks.firstIndex { $0.section == section } ?? marks.lastIndex { $0.section < section }
    }

    func chapter(section: Int, report: ChapterReport?) -> Int? {
        guard let report else { return chapter(section: section) }
        return report.mark ?? marks.lastIndex { $0.section < section }
    }

    /// Whether the page is at the end of its chapter: the next one starts right after it, in this
    /// section or at the beginning of the next.
    func ends(section: Int, report: ChapterReport?) -> Bool {
        guard let report, report.last else { return false }
        let next = (chapter(section: section, report: report) ?? -1) + 1
        guard marks.indices.contains(next) else { return true }
        // One that starts further down in the next section has this chapter's last lines above it.
        return marks[next].section == section || (marks[next].section == section + 1 && marks[next].fragment == nil)
    }

    // MARK: Where the story ends

    /// Only as a whole title: a last chapter may well be called "Extraction" or "Cover of Night".
    private static let words: Set<String> = [
        "notes", "endnotes", "footnotes", "bibliography", "references", "sources", "index", "glossary", "copyright", "credits", "permissions",
        "colophon", "newsletter", "newsletters", "excerpt", "extract", "preview", "bonus chapter", "interview", "backlist", "contents",
        "table of contents", "cover", "back cover", "back ad", "advertisement", "imprint", "dramatis personae", "further reading",
        "discover more", "coming soon", "landmarks", "afterword", "keep reading", "also from the publisher", "more from the publisher",
        "praise", "books by the author", "more by the author",
    ]
    private static let phrases: [String] = [
        "acknowledg", "about the author", "about the publisher", "about the translator", "about the type", "about this book", "also by",
        "other books by", "other titles by", "by the same author", "author's note",
        "a note from the author", "a note on the", "note on the", "translator's note", "appendix", "appendices", "copyright page",
        "sign up for", "excerpt from", "an excerpt from", "extract from", "an extract from", "preview of", "a preview of",
        "sneak peek", "a sneak peek", "reading group", "discussion questions", "questions for discussion", "a conversation with",
        "an interview with", "interview with", "cast of characters", "list of characters", "enjoyed this book",
    ]

    static func isBackMatter(_ title: String) -> Bool {
        let t = title.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
        return words.contains(t) || phrases.contains { t.hasPrefix($0) }
    }

    /// The last chapter of the story itself, when thanks, notes or advertisements follow it. nil when
    /// the book simply ends, or its contents don't say.
    func storyEnd(lengths: [Int]?) -> Int? {
        guard marks.count > 1, let last = marks.lastIndex(where: { !Self.isBackMatter($0.title) }), last < marks.count - 1 else { return nil }
        // Something has gone wrong if most of the book comes after its end.
        if let lengths, lengths.count == sections {
            let end = marks[last + 1].section
            guard Double(lengths[..<end].reduce(0, +)) >= 0.5 * Double(lengths.reduce(0, +)) else { return nil }
        }
        return last
    }
}

/// Counts a chapter's pages across the files it is cut into. Only the file on screen is laid out:
/// the others count as they did when they were read, and before that by the length of their text.
struct ChapterPages {
    private struct Pages { var count: Int; var lead: Int; var tail: Int }
    private var measured: [Int: Pages] = [:]

    mutating func note(section: Int, _ report: ChapterReport) {
        // Another size or font: what was measured before was of other pages.
        if let known = measured[section], known.count != report.count { measured = [:] }
        measured[section] = Pages(count: report.count, lead: report.lead, tail: report.tail)
    }

    /// The page on screen within its chapter, from 1, and how many the chapter has.
    func place(section: Int, _ report: ChapterReport, in chapters: BookChapters, lengths: [Int]?) -> (page: Int, count: Int) {
        let pages = max(1, measured.values.reduce(0) { $0 + $1.count })
        let read = lengths.map { l in measured.keys.reduce(0) { $0 + (l.indices.contains($1) ? l[$1] : 0) } } ?? 0
        let perPage = max(1, Double(read) / Double(pages))
        let total = lengths?.count ?? 0

        func size(_ s: Int, _ part: KeyPath<Pages, Int>) -> Int {
            if let known = measured[s] { return known[keyPath: part] }
            guard let lengths, read > 0, lengths.indices.contains(s) else { return 0 }
            let all = max(1, Int((Double(lengths[s]) / perPage).rounded(.up)))
            let here = chapters.marks.filter { $0.section == s }
            // One starting at the top of its file has nothing before it.
            if part == \.lead, here.first?.fragment == nil, !here.isEmpty { return 0 }
            return here.count > 1 ? max(1, all / here.count) : all
        }

        var before = 0, after = 0
        if report.mark == nil {
            let start = chapters.marks.last { $0.section < section }?.section
            for s in (start ?? 0)..<max(section, start ?? 0) { before += s == start ? size(s, \.tail) : size(s, \.count) }
        }
        if report.to >= report.count {
            for s in section + 1..<max(total, section + 1) {
                if chapters.marks.contains(where: { $0.section == s }) { after += size(s, \.lead); break }
                after += size(s, \.count)
            }
        }
        let page = before + report.page - report.from + 1
        return (max(1, page), max(page, before + report.to - report.from + after, 1))
    }
}
