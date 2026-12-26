import Foundation

// Where people are named, on the device and as far as the reader has read: last seen, first named,
// who is on this page and in this chapter. Works off the main thread, so a page turn never waits.

/// A sentence somebody is named in, in three parts, so the name can stand out.
struct Excerpt: Hashable, Sendable {
    var before: String
    var name: String
    var after: String

    var text: String { before + name + after }
}

/// One place somebody is named.
struct Mention: Hashable, Sendable {
    /// The section's place in the book, and its file.
    var position: Int
    var resource: String
    var href: String?
    var fraction: Double
    var excerpt: Excerpt
    /// In the chapter being read, and on the page on screen.
    var inChapter = false
    var onPage = false

    /// What opens the page on it, with the name marked.
    func locator(revision: String) -> PublicationLocator {
        PublicationLocator(revisionId: revision, resourceId: resource, href: href, progression: fraction, highlight: excerpt.name)
    }
}

/// How far the book may be looked through, and the page the question comes from.
struct ReadingSpot: Hashable, Sendable {
    /// The section reading has come to, and how far into it; `.max` for a finished book.
    var position: Int
    var end: PagePoint
    /// The page on screen: what is named there isn't "last seen".
    var page: Page? = nil
    /// Where the chapter being read begins: its section, and the spot in it unless that's its top.
    var chapter: Int
    var chapterFragment: String? = nil

    struct Page: Hashable, Sendable {
        var position: Int
        var start: PagePoint
        var end: PagePoint
    }
}

extension FindLogic {
    /// The spot of a saved place, by the same rule Find goes by; nil when nothing may be searched.
    static func spot(book: Publication?, locator: PublicationLocator?, sectionPosition: Int? = nil,
                     in items: [PublicationReadingOrderItem], revisionId: String) -> ReadingSpot? {
        switch localReach(book: book, locator: locator, sectionPosition: sectionPosition, in: items, revisionId: revisionId) {
        case .none: return nil
        case .all: return ReadingSpot(position: .max, end: PagePoint(fraction: 1), chapter: items.last?.position ?? 0)
        case .upTo(let position, let far):
            return ReadingSpot(position: position, end: PagePoint(fraction: far ?? 1), chapter: position)
        }
    }
}

/// Who is named near the reader.
struct PeopleHere: Equatable, Sendable {
    /// On the page on screen, in order, and how often.
    var page: [String] = []
    var pageCounts: [String: Int] = [:]
    /// In the chapter so far and how often, the page included.
    var chapter: [String: Int] = [:]
}

/// A book's text for looking people up. Sections are read when they are needed and kept.
actor BookText {
    let revision: String
    private let items: [PublicationReadingOrderItem]
    private var texts: [Int: SectionText] = [:]

    /// The names being looked for, and what was found of them. The cast, and one with somebody
    /// new added, are asked for in turn.
    private struct Names {
        var people: [NamedPerson]
        var index: NameIndex
        var hits: [Int: [NameHit]] = [:]
    }
    private var names: [Names] = []

    init(items: [PublicationReadingOrderItem], revision: String) {
        self.items = items.sorted { $0.position < $1.position }
        self.revision = revision
    }

    /// Whether there is any text here; a book not on the device has none.
    nonisolated var hasText: Bool { items.contains { $0.resource.contentHtml?.isEmpty == false } }

    private func text(_ i: Int) -> SectionText {
        if let known = texts[i] { return known }
        let made = SectionText(html: items[i].resource.contentHtml ?? "")
        texts[i] = made
        return made
    }

    private func hits(_ i: Int, of people: [NamedPerson]) -> [NameHit] {
        let at: Int
        if let known = names.firstIndex(where: { $0.people == people }) { at = known } else {
            if names.count > 1 { names.removeFirst() }
            names.append(Names(people: people, index: NameIndex(people)))
            at = names.count - 1
        }
        if let known = names[at].hits[i] { return known }
        let found = names[at].index.hits(in: text(i))
        names[at].hits[i] = found
        return found
    }

    /// How much of a section may be looked at: nothing past the reader's place.
    private func limit(_ i: Int, _ spot: ReadingSpot) -> Int {
        let position = items[i].position
        if position > spot.position { return 0 }
        return position == spot.position ? text(i).end(of: spot.end) : text(i).bytes.count
    }

    /// The page on screen, in the bytes of its section.
    private func page(_ i: Int, _ spot: ReadingSpot) -> Range<Int>? {
        guard let page = spot.page, items[i].position == page.position else { return nil }
        let from = text(i).start(of: page.start), to = text(i).end(of: page.end)
        return from..<max(from, to)
    }

    private func mention(_ hit: NameHit, _ i: Int, _ spot: ReadingSpot) -> Mention {
        let item = items[i], text = text(i)
        return Mention(position: item.position, resource: item.resource.id, href: item.resource.href,
                       fraction: text.fraction(at: hit.start), excerpt: text.excerpt(hit.start..<hit.end, upTo: limit(i, spot)),
                       inChapter: item.position >= spot.chapter && hit.start >= chapterStart(i, spot),
                       onPage: page(i, spot)?.contains(hit.start) == true)
    }

    /// Who is on the page and in the chapter so far.
    func here(_ people: [NamedPerson], _ spot: ReadingSpot) async -> PeopleHere {
        var out = PeopleHere()
        // Further back or further on than the reader's place, a page looked at is still a page seen.
        if let page = spot.page, let i = items.firstIndex(where: { $0.position == page.position }), let range = self.page(i, spot) {
            for hit in hits(i, of: people) where range.contains(hit.start) && hit.end <= range.upperBound {
                let name = people[hit.person].name
                if !out.page.contains(name) { out.page.append(name) }
                out.pageCounts[name, default: 0] += 1
            }
        }
        for i in items.indices where items[i].position >= spot.chapter && items[i].position <= spot.position {
            if Task.isCancelled { return out }
            let end = limit(i, spot), from = chapterStart(i, spot)
            for hit in hits(i, of: people) where hit.start >= from && hit.end <= end { out.chapter[people[hit.person].name, default: 0] += 1 }
            await Task.yield()
        }
        for name in out.page where out.chapter[name] == nil { out.chapter[name] = 1 }
        return out
    }

    private func chapterStart(_ i: Int, _ spot: ReadingSpot) -> Int {
        guard items[i].position == spot.chapter, let fragment = spot.chapterFragment, let html = items[i].resource.contentHtml,
              let share = SectionText.offset(ofFragment: fragment, in: html) else { return 0 }
        return Int(share * Double(text(i).bytes.count))
    }

    /// The last place somebody is named before the page on screen.
    func last(_ person: Int, of people: [NamedPerson], _ spot: ReadingSpot) async -> Mention? {
        for i in items.indices.reversed() where items[i].position <= spot.position {
            if Task.isCancelled { return nil }
            let end = limit(i, spot), page = page(i, spot)
            if let hit = hits(i, of: people).last(where: { $0.person == person && $0.end <= end && page?.contains($0.start) != true }) {
                return mention(hit, i, spot)
            }
            await Task.yield()
        }
        return nil
    }

    /// The first place somebody is named, which may be on this very page.
    func first(_ person: Int, of people: [NamedPerson], _ spot: ReadingSpot) async -> Mention? {
        for i in items.indices where items[i].position <= spot.position {
            if Task.isCancelled { return nil }
            let end = limit(i, spot)
            if let hit = hits(i, of: people).first(where: { $0.person == person && $0.end <= end }) { return mention(hit, i, spot) }
            await Task.yield()
        }
        return nil
    }

    /// Every place, the latest first. The count goes on past the limit.
    func all(_ person: Int, of people: [NamedPerson], _ spot: ReadingSpot, limit cap: Int = 200) async -> (shown: [Mention], count: Int) {
        var found: [Mention] = [], count = 0
        for i in items.indices.reversed() where items[i].position <= spot.position {
            if Task.isCancelled { break }
            let end = limit(i, spot)
            for hit in hits(i, of: people).reversed() where hit.person == person && hit.end <= end {
                count += 1
                if found.count < cap { found.append(mention(hit, i, spot)) }
            }
            await Task.yield()
        }
        return (found, count)
    }

    /// The first paragraph of a section that names both: where a tie between them was most likely
    /// told. nil when none does.
    func together(_ a: Int, _ b: Int, of people: [NamedPerson], in position: Int, _ spot: ReadingSpot) -> Mention? {
        guard let i = items.firstIndex(where: { $0.position == position }) else { return nil }
        let end = limit(i, spot), text = text(i)
        var line = -1, seen: [Int: NameHit] = [:]
        for hit in hits(i, of: people) where hit.end <= end && (hit.person == a || hit.person == b) {
            let start = text.lineStart(hit.start)
            if start != line { line = start; seen = [:] }
            if seen[hit.person] == nil { seen[hit.person] = hit }
            if let x = seen[a], let y = seen[b] { return mention(x.start < y.start ? x : y, i, spot) }
        }
        return nil
    }
}

extension SectionText {
    func lineStart(_ offset: Int) -> Int {
        var i = offset
        while i > 0, bytes[i - 1] != 0x0A { i -= 1 }
        return i
    }

    /// The text sentence by sentence, each with the quote that closes it.
    func sentences() -> [String] {
        var found: [String] = [], from = 0, i = 0
        while i < bytes.count {
            i += 1
            guard isBreak(i - 1) else { continue }
            // "Stop!" and "What?!" run on; so does anything without a space after it.
            while i < bytes.count, isBreak(i) || closer(i) != nil { i += closer(i) ?? 1 }
            if i < bytes.count, bytes[i - 1] != 0x0A, bytes[i] != 0x20, bytes[i] != 0x0A { continue }
            found.append(string(from..<i))
            from = i
        }
        found.append(string(from..<bytes.count))
        return found.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// The sentence around a name, no longer than a few lines and never past `end`, where reading
    /// has come to.
    func excerpt(_ name: Range<Int>, upTo end: Int, most: Int = 200) -> Excerpt {
        let end = min(max(end, name.upperBound), bytes.count)
        var from = name.lowerBound, to = name.upperBound
        while from > 0, !isBreak(from - 1) { from -= 1 }
        // What closes the sentence before isn't part of this one.
        if from > 0 { while from < name.lowerBound, let n = closer(from) { from += n } }
        while from < name.lowerBound, bytes[from] == 0x20 || bytes[from] == 0x0A { from += 1 }
        while to < end, bytes[to] != 0x0A {
            to += 1
            guard isBreak(to - 1) else { continue }
            // The closing quote belongs to its sentence.
            while to < end, let n = closer(to) { to += n }
            break
        }
        var cutFront = false, cutBack = to < bytes.count && to == end && !isBreak(to - 1) && bytes[to] != 0x0A
        let room = max(40, most - name.count)
        if name.lowerBound - from > room * 3 / 5, name.lowerBound - from + to - name.upperBound > room {
            from = name.lowerBound - room * 3 / 5
            while from < name.lowerBound, bytes[from] != 0x20 { from += 1 }
            while from < name.lowerBound, bytes[from] == 0x20 { from += 1 }
            cutFront = true
        }
        let left = room - (name.lowerBound - from)
        if to - name.upperBound > left {
            to = name.upperBound + left
            while to > name.upperBound, bytes[to] != 0x20 { to -= 1 }
            cutBack = true
        }
        return Excerpt(before: (cutFront ? "…" : "") + string(from..<name.lowerBound), name: string(name),
                       after: Self.trimmed(string(name.upperBound..<to)) + (cutBack ? "…" : ""))
    }

    private static func trimmed(_ text: String) -> String {
        var text = text
        while text.last?.isWhitespace == true { text.removeLast() }
        return text
    }

    /// A closing quotation mark or bracket at this place, and its length.
    private func closer(_ i: Int) -> Int? {
        if bytes[i] == 0x22 || bytes[i] == 0x27 || bytes[i] == 0x29 { return 1 }
        // ” and ’
        if i + 2 < bytes.count, bytes[i] == 0xE2, bytes[i + 1] == 0x80, bytes[i + 2] == 0x9D || bytes[i + 2] == 0x99 { return 3 }
        return nil
    }

    /// What is said and who says it are one sentence: “Eels?” asked Maren.
    private func saysWho(_ i: Int) -> Bool {
        var j = i + 1
        while j < bytes.count, bytes[j] == 0x21 || bytes[j] == 0x3F || bytes[j] == 0x2E { j += 1 }
        let quote = j
        while j < bytes.count, let n = closer(j) { j += n }
        return j > quote && j + 1 < bytes.count && bytes[j] == 0x20 && (0x61...0x7A).contains(bytes[j + 1])
    }

    /// Whether the byte ends a sentence: a full stop, but not the one of "Mr." or "J.".
    private func isBreak(_ i: Int) -> Bool {
        switch bytes[i] {
        case 0x0A: return true
        case 0x21, 0x3F: return !saysWho(i)
        case 0x2E:
            if i + 1 < bytes.count, (0x30...0x39).contains(bytes[i + 1]) { return false }
            if saysWho(i) { return false }
            var start = i
            while start > 0, i - start < 12, bytes[start - 1] >= 0x41, bytes[start - 1] != 0x5F { start -= 1 }
            let word = string(start..<i)
            return !(word.count == 1 && word.first?.isUppercase == true) && !WhoLogic.titles.contains(word.lowercased()) && word != "St"
        case 0xA6: return i > 1 && bytes[i - 1] == 0x80 && bytes[i - 2] == 0xE2 && !saysWho(i) // …
        default: return false
        }
    }
}
