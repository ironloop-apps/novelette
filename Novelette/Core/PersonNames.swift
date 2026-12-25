import Foundation

// Finding people in a book's own text, on the device: whole words, their other names, and no
// further than the reader has read. Foundation-only, so the rules are unit tested in
// NoveletteTests/Portable.

/// A spot in a section: how far through its text, and the words there. The words place it to the
/// letter; the share alone is only near.
struct PagePoint: Hashable, Sendable {
    var fraction: Double
    var quote: String? = nil
}

/// The page on screen, as the page itself reports it.
struct PageSpan: Hashable, Sendable {
    var resource: String
    var start: PagePoint
    var end: PagePoint
}

/// A section's text, a line for each paragraph. Kept as bytes: a place in it is then a number, and
/// going to one costs nothing however long the section is.
struct SectionText: Sendable {
    let bytes: [UInt8]

    init(html: String) { bytes = Array(FindLogic.paragraphs(from: html).joined(separator: "\n").utf8) }
    init(text: String) { bytes = Array(text.utf8) }

    var isEmpty: Bool { bytes.isEmpty }

    func string(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

    /// How far through the text a place is, counted as the page counts it (UTF-16).
    func fraction(at offset: Int) -> Double {
        let total = units(bytes.count)
        return total == 0 ? 0 : Double(units(offset)) / Double(total)
    }

    private func units(_ end: Int) -> Int {
        var n = 0
        for b in bytes[..<min(end, bytes.count)] where b & 0xC0 != 0x80 { n += b >= 0xF0 ? 2 : 1 }
        return n
    }

    private func offset(fraction: Double) -> Int {
        let wanted = Int((min(max(fraction, 0), 1) * Double(units(bytes.count))).rounded())
        var n = 0
        for (i, b) in bytes.enumerated() where b & 0xC0 != 0x80 {
            if n >= wanted { return i }
            n += b >= 0xF0 ? 2 : 1
        }
        return bytes.count
    }

    /// Where a spot begins: at its words, or at the start of the word nearest to it.
    func start(of point: PagePoint) -> Int { quoted(point)?.lowerBound ?? wordStart(offset(fraction: point.fraction)) }

    /// Where it ends: after its words, or before a word it falls in the middle of, so nothing
    /// further on is counted as read.
    func end(of point: PagePoint) -> Int {
        if let words = quoted(point) { return words.upperBound }
        return point.fraction >= 1 ? bytes.count : wordStart(offset(fraction: point.fraction))
    }

    private func wordStart(_ offset: Int) -> Int {
        guard offset < bytes.count else { return bytes.count }
        var i = offset
        while i > 0, bytes[i - 1] != 0x20, bytes[i - 1] != 0x0A { i -= 1 }
        return i
    }

    /// The copy of the spot's words nearest to it.
    private func quoted(_ point: PagePoint) -> Range<Int>? {
        guard let quote = point.quote else { return nil }
        let words = Array(InlineHTML.collapse(quote).trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard words.count > 1, words.count <= bytes.count else { return nil }
        let near = offset(fraction: point.fraction)
        var best: Int?
        for i in 0...(bytes.count - words.count) where bytes[i] == words[0] {
            guard bytes[i..<(i + words.count)].elementsEqual(words) else { continue }
            if let b = best, abs(b - near) <= abs(i - near) { break }
            best = i
        }
        // The same words a long way off are not the ones on the page.
        guard let best, abs(best - near) <= max(4000, bytes.count / 20) else { return nil }
        return best..<(best + words.count)
    }

    /// Where the element with this id begins, for a chapter that starts further down in its file.
    static func offset(ofFragment fragment: String, in html: String) -> Double? {
        let found = ["id=\"\(fragment)\"", "id='\(fragment)'", "name=\"\(fragment)\""].compactMap { html.range(of: $0)?.lowerBound }.min()
        guard let found, let tag = html[..<found].lastIndex(of: "<") else { return nil }
        let whole = SectionText(html: html).bytes.count
        return whole == 0 ? nil : Double(SectionText(html: String(html[..<tag])).bytes.count) / Double(whole)
    }
}

/// A word of the text, as names are compared: without case, accents or a possessive.
struct NameToken: Hashable, Sendable {
    var key: String
    /// Bytes, without the possessive.
    var start: Int
    var end: Int
    var capital: Bool
    /// First in its sentence, where any word has a capital.
    var opens: Bool
    /// Nothing but a space between it and the word before ("Dr. Brandt" too).
    var joined: Bool
}

extension NameToken {
    static func tokens(_ bytes: [UInt8]) -> [NameToken] {
        var found: [NameToken] = []
        found.reserveCapacity(bytes.count / 6)
        var i = 0, opens = true, joined = false
        while i < bytes.count {
            let (value, length) = scalar(bytes, i)
            guard isLetter(value) else {
                switch value {
                case 0x20, 0x09, 0xA0: break
                case 0x2E: // A full stop, unless it only shortens a title or a first name.
                    if let last = found.last, last.end == i, WhoLogic.titles.contains(last.key) || (last.capital && last.end - last.start == 1) || last.key == "st" { break }
                    opens = true; joined = false
                case 0x21, 0x3F, 0x3A, 0x2026, 0x22, 0x201C, 0x201D, 0x2018, 0x27, 0x2019, 0x2014, 0x2013, 0x28, 0x0A, 0xAB, 0xBB, 0x2A: opens = true; joined = false
                default: joined = false
                }
                i += length
                continue
            }
            // One word: letters and digits, with an apostrophe or a hyphen between two of them.
            let start = i
            var plain = value < 0x80, capital: Bool?, own: [UInt8] = [], after = i
            while after < bytes.count {
                let (v, n) = scalar(bytes, after)
                if isLetter(v) {
                    if v >= 0x80 { plain = false }
                    if capital == nil, let u = Unicode.Scalar(v), u.properties.isAlphabetic { capital = u.properties.isUppercase }
                    own.append(contentsOf: bytes[after..<(after + n)])
                } else if v == 0x27 || v == 0x2019 || v == 0x2D || v == 0xAD, after + n < bytes.count, isLetter(scalar(bytes, after + n).0) {
                    if v != 0xAD { own.append(v == 0x2D ? 0x2D : 0x27) }
                } else { break }
                after += n
            }
            i = after
            var key = String(decoding: own, as: UTF8.self)
            key = plain ? key.lowercased() : key.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            var end = after
            if key.hasSuffix("'s") {
                key.removeLast(2)
                end -= bytes[after - 2] == 0x27 ? 2 : 4
            }
            found.append(NameToken(key: WhoLogic.shortTitles[key] ?? key, start: start, end: end, capital: capital ?? false, opens: opens, joined: joined))
            opens = false
            joined = end == after
        }
        return found
    }

    private static func isLetter(_ v: UInt32) -> Bool {
        if v < 0x80 { return (0x61...0x7A).contains(v) || (0x41...0x5A).contains(v) || (0x30...0x39).contains(v) }
        if v < 0xC0 { return v == 0xAA || v == 0xB5 || v == 0xBA }
        guard let u = Unicode.Scalar(v) else { return false }
        return u.properties.isAlphabetic || (0x300...0x36F).contains(v)
    }

    private static func scalar(_ bytes: [UInt8], _ i: Int) -> (UInt32, Int) {
        let b = UInt32(bytes[i])
        func next(_ n: Int) -> UInt32 { i + n < bytes.count ? UInt32(bytes[i + n] & 0x3F) : 0 }
        if b < 0x80 { return (b, 1) }
        if b < 0xE0 { return ((b & 0x1F) << 6 | next(1), 2) }
        if b < 0xF0 { return ((b & 0x0F) << 12 | next(1) << 6 | next(2), 3) }
        return ((b & 0x07) << 18 | next(1) << 12 | next(2) << 6 | next(3), 4)
    }
}

/// Somebody (or something) the book names, with every other name known for them.
struct NamedPerson: Hashable, Sendable {
    var name: String
    var aliases: [String] = []
    /// Every way the server knows the book to write them. With these nothing is guessed.
    var forms: [String]? = nil
    /// As the server has it: person, group, place, ship, term. nil counts as a person.
    var kind: String? = nil

    var isPerson: Bool { kind == nil || kind?.lowercased() == "person" }
}

/// Somebody named in a section: which of the cast, and where.
struct NameHit: Hashable, Sendable {
    var person: Int
    var start: Int
    var end: Int
}

/// Every way the cast is named, so one pass over the text finds them all. What two people share
/// (a surname, "the captain") is nobody in particular; the longest name at a spot is the one meant.
struct NameIndex: Sendable {
    /// How a name came by its form. A name of one's own beats another's by-name, and that beats a
    /// mere part of a name.
    private enum Strength: Int { case own, alias, part }

    private struct Form: Sendable {
        var words: [String]
        var capitals: [Bool]
        /// -1: more than one of them.
        var person: Int
        var strength: Strength
        /// Of one word without a capital: only after "the".
        var needsThe = false
    }

    private var byFirst: [String: [Form]] = [:]
    private var singles: Set<String> = []

    init(_ people: [NamedPerson]) {
        var forms: [String: Form] = [:]
        func add(_ tokens: [NameToken], _ person: Int, _ strength: Strength, loose: Bool = false) {
            guard !tokens.isEmpty, tokens.contains(where: { $0.key.count > 1 }) else { return }
            let words = tokens.map(\.key)
            var form = Form(words: words, capitals: tokens.map { loose ? false : $0.capital }, person: person, strength: strength)
            if WhoLogic.articles.contains(words[0]) { form.capitals[0] = false }
            if words.count == 1 {
                // "The" or "Captain" alone names nobody.
                if WhoLogic.titles.contains(words[0]) || Self.openers.contains(words[0]) { return }
                form.needsThe = !tokens[0].capital
            }
            let id = words.joined(separator: " ")
            guard let known = forms[id] else { forms[id] = form; return }
            // Two entries of the very same name are one to the text: the first has it.
            if known.person == person || (strength == .own && known.strength == .own) { return }
            if strength.rawValue < known.strength.rawValue { forms[id] = form }
            else if strength == known.strength { forms[id]?.person = -1 }
        }

        for (i, person) in people.enumerated() {
            let own = NameToken.tokens(Array(person.name.utf8))
            let names = [(own, Strength.own)] + (person.forms ?? person.aliases).map { (NameToken.tokens(Array($0.utf8)), Strength.alias) }
            for (tokens, strength) in names {
                guard let first = tokens.first else { continue }
                let led = WhoLogic.articles.contains(first.key)
                add(tokens, i, strength, loose: person.isPerson && led && tokens.count == 2)
                guard led || person.isPerson else { continue }
                // "Lantern Hall" of "The Lantern Hall".
                let rest = Array(tokens.dropFirst(led ? 1 : 0))
                if led, !rest.isEmpty, rest.allSatisfy(\.capital) { add(rest, i, .part) }
                if person.isPerson, person.forms == nil { for part in Self.parts(rest) { add(part, i, .part) } }
            }
        }
        for form in forms.values {
            byFirst[form.words[0], default: []].append(form)
            if form.words.count == 1 { singles.insert(form.words[0]) }
        }
        for key in byFirst.keys { byFirst[key]?.sort { $0.words.count > $1.words.count } }
    }

    /// The shorter ways to say a person's name: "Ysolde", "Crake", "Captain Crake", "Ysolde Crake".
    private static func parts(_ tokens: [NameToken]) -> [[NameToken]] {
        // "Nils the ropemaker" is Nils: what follows the name isn't one.
        let lead = Array(tokens.prefix { $0.capital })
        let core = lead.filter { $0.key.count > 1 && !WhoLogic.titles.contains($0.key) && !Self.openers.contains($0.key) }
        guard let first = core.first, let last = core.last else { return [] }
        var out = [[first]]
        if core.count > 1 {
            out.append([last])
            out.append([first, last])
        }
        if let title = lead.first, WhoLogic.titles.contains(title.key) {
            out.append([title, last])
            if core.count > 1 { out.append([title, first]) }
        }
        return out
    }

    /// Everyone named in a section, in order.
    func hits(in section: SectionText) -> [NameHit] {
        let tokens = NameToken.tokens(section.bytes)
        // A word that this very section also writes small ("rose", "will") is a word first.
        var small: Set<String> = []
        for t in tokens where !t.capital && singles.contains(t.key) { small.insert(t.key) }
        var found: [NameHit] = []
        var i = 0
        while i < tokens.count {
            guard let form = byFirst[tokens[i].key]?.first(where: { matches($0, tokens, i, small) }) else { i += 1; continue }
            let last = tokens[i + form.words.count - 1]
            if form.person >= 0 { found.append(NameHit(person: form.person, start: tokens[i].start, end: last.end)) }
            i += form.words.count
        }
        return found
    }

    private func matches(_ form: Form, _ tokens: [NameToken], _ i: Int, _ small: Set<String>) -> Bool {
        guard i + form.words.count <= tokens.count else { return false }
        for (n, word) in form.words.enumerated() {
            let t = tokens[i + n]
            guard t.key == word, n == 0 || t.joined, t.capital || !form.capitals[n] else { return false }
        }
        guard form.words.count == 1 else { return true }
        let t = tokens[i], before = i > 0 && t.joined ? tokens[i - 1] : nil
        if form.needsThe { return before.map { $0.key == "the" } ?? false }
        let after = i + 1 < tokens.count && tokens[i + 1].joined ? tokens[i + 1] : nil
        if Self.words.contains(t.key) || small.contains(t.key) {
            // "Will you come?" is no Will; "Will laughed" is.
            if t.opens, !(after.map { Self.deeds.contains($0.key) } ?? false), i + 1 >= tokens.count || tokens[i + 1].start - t.end < 2 { return false }
        }
        if Self.months.contains(t.key) {
            if let before, Self.beforeMonths.contains(before.key) { return false }
            if let after, after.key.first?.isNumber == true { return false }
        }
        guard form.strength != .own else { return true }
        // Part of a name nobody here has: "Mark Twain" is not Mark Halloway.
        if let after, after.capital, after.key != "i", !Self.months.contains(after.key) { return false }
        if form.strength == .part, let before, before.capital, before.key.count > 1,
           !WhoLogic.titles.contains(before.key), !Self.openers.contains(before.key) { return false }
        return true
    }

    /// Capitals that only open a sentence. Will is somebody's name often enough.
    static let openers = WhoLogic.openers.subtracting(["will"])

    /// Names that are also everyday words.
    private static let words: Set<String> = [
        "will", "may", "rose", "hope", "faith", "grace", "joy", "mark", "bill", "frank", "rob", "pat", "drew", "chase", "grant", "art",
        "dawn", "summer", "autumn", "hunter", "young", "king", "april", "june", "august", "march", "sue", "guy", "rich", "miles", "penny",
        "ivy", "lily", "daisy", "olive", "ginger", "pearl", "ruby", "amber", "crystal", "angel", "ray", "skip", "chance", "cook", "robin",
        "jay", "cliff", "dale", "heath", "lance", "reed", "brook", "sandy", "stone", "wade", "ward", "patience", "prudence", "charity",
        "victor", "sterling", "dean", "earl", "duke", "baron", "judge", "bishop", "fox", "wolf", "bear", "ash", "sky", "star", "moon",
        "storm", "rain", "river", "ocean", "sunny", "merry", "happy", "precious", "honey", "melody", "harmony", "destiny", "iris", "jade",
        "basil", "gene", "jack", "nick", "dick", "harry", "carol", "eve", "bliss", "pike", "swift", "sharp", "strong", "small", "little",
        "long", "short", "brown", "black", "white", "green", "gray", "grey", "major", "general", "page", "case", "love", "bell", "church",
        "wood", "woods", "field", "fields", "hill", "hall", "north", "west", "east", "south", "winter", "spring", "monday", "friday", "sunday",
    ]
    private static let months: Set<String> = ["march", "april", "may", "june", "august"]
    private static let beforeMonths: Set<String> = ["in", "last", "next", "this", "by", "since", "until", "till", "early", "late", "mid", "of", "every", "through", "during", "before", "after"]
    /// What follows a name at the start of a sentence, and hardly ever a question or an order.
    private static let deeds: Set<String> = [
        "said", "says", "asked", "replied", "answered", "nodded", "shrugged", "laughed", "smiled", "whispered", "frowned", "turned", "looked",
        "shook", "sighed", "and", "had", "has", "was", "went", "came", "took", "stood", "sat", "knew", "thought", "felt", "did", "grinned", "stared",
    ]
}
