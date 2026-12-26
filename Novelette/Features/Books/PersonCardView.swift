import SwiftUI

// One card for a person, wherever one is tapped: a name held in the text, People, the map, Catch
// Up. What it says is decided in Core/PersonCard.swift; the places come from the book's text on
// this device (Core/PersonMentions.swift), so it needs no connection and never goes past the page.

/// The people of an open book, or of a book's page, around the reader's place.
@MainActor
@Observable
final class BookPeople {
    struct Source {
        var text: BookText
        /// nil: nothing may be looked through.
        var spot: ReadingSpot?
    }

    let ai: BookAISession
    /// The contents' name for a spine position.
    let label: (Int) -> String?
    private let source: () async -> Source?

    /// Who is on the page and in the chapter, as of the last look.
    private(set) var here = PeopleHere()
    private(set) var spot: ReadingSpot?
    /// Counts the looks, so what hangs on one starts again after the next.
    private(set) var looks = 0
    @ObservationIgnored private(set) var text: BookText?

    init(ai: BookAISession, label: @escaping (Int) -> String?, source: @escaping () async -> Source?) {
        self.ai = ai
        self.label = label
        self.source = source
    }

    var items: [PublicationWho.Item] { ai.who?.items ?? [] }
    /// People of the volumes before who haven't come back yet.
    var earlier: [EarlierPerson] { PeopleListLogic.returning(ai.earlier, beside: items) }
    /// Everybody a name here can mean.
    var known: [PublicationWho.Item] { items + earlier.map(\.item) }
    /// Nothing the server told of a later section counts.
    var upto: Int { ai.who?.upto ?? .max }

    /// Finds the reader's place and who is there. The names first: they are there at once, the
    /// people around them a moment later.
    func look() async {
        let found = await source()
        guard !Task.isCancelled else { return }
        text = found?.text
        spot = found?.spot
        if let text, let spot { here = await text.here(PersonCardLogic.cast(known), spot) } else { here = PeopleHere() }
        guard !Task.isCancelled else { return }
        looks += 1
    }

    /// Who the words may name: somebody of the finished chapters, or else a name from the text.
    func cards(for words: String) -> [PersonCard] {
        // By every way the book writes them, where the server knows those.
        let items = known
        let written = items.map { item in
            var item = item
            item.aliases = (item.aliases ?? []) + (item.names ?? [])
            return item
        }
        if case .found(let found) = WhoLogic.find(words, in: written) {
            let names = found.map(\.name), people = names.compactMap { name in items.first { $0.name == name } }
            // Of several, the ones of this chapter first.
            let near = people.filter { here.chapter[$0.name] != nil }, far = people.filter { here.chapter[$0.name] == nil }
            return (near + far).map(card)
        }
        return PersonCardLogic.nameIn(words).map { [PersonCardLogic.new($0)] } ?? []
    }

    func card(_ item: PublicationWho.Item) -> PersonCard {
        var card = PersonCardLogic.card(item, relations: ai.relations, here: here, upto: upto, label: label)
        if !items.contains(where: { $0.name == item.name }) { card.book = ai.earlier.first { $0.item.name == item.name }?.book }
        return card
    }

    /// The cast with this person in it, and which one they are.
    func cast(with card: PersonCard) -> (people: [NamedPerson], at: Int)? {
        let people = PersonCardLogic.cast(known, adding: card.isNew ? card.name : nil)
        return people.lastIndex { TieLogic.key($0.name) == TieLogic.key(card.name) }.map { (people, $0) }
    }

    /// The last place before this page somebody is named.
    func lastSeen(_ card: PersonCard) async -> PublicationLocator? {
        guard let text, let spot, let (people, at) = cast(with: card) else { return nil }
        return await text.last(at, of: people, spot)?.locator(revision: text.revision)
    }

    /// Where a tie was told: the sentence the server gives, else the first paragraph of that section
    /// that names both, else the section.
    func told(_ tie: PersonTie, of card: PersonCard) async -> (PublicationLocator?, Int)? {
        guard let position = tie.place?.position ?? tie.since?.position else { return nil }
        // The server's own sentence, or at least where the two are first named together.
        if let place = tie.place, let locator = place.locator, place.quote != nil || (locator.progression ?? 0) > 0 { return (locator, position) }
        guard let text, let spot, let (people, me) = cast(with: card), let them = people.firstIndex(where: { TieLogic.key($0.name) == TieLogic.key(tie.other) }) else { return (nil, position) }
        return (await text.together(me, them, of: people, in: position, spot)?.locator(revision: text.revision), position)
    }

    /// Every place somebody is named, for Find; nil without the book's text here.
    func mentions(of card: PersonCard) async -> (results: [BookFindResult], count: Int)? {
        guard let text, let spot, text.hasText, let (people, at) = cast(with: card) else { return nil }
        let found = await text.all(at, of: people, spot)
        return (found.shown.map { mention in
            BookFindResult(publicationId: ai.bookId, position: mention.position, sectionLabel: label(mention.position), snippet: mention.excerpt.text,
                           sentence: nil, score: nil, match: "plain", locator: mention.locator(revision: text.revision))
        }, found.count)
    }
}

/// Where a card leads. Each closes what it hangs from first; nil where a way isn't offered.
struct PersonDoors {
    var jump: (PublicationLocator?, Int?) -> Void
    var map: ((String) -> Void)? = nil
    var mentions: ((PersonCard) -> Void)? = nil
    var ask: ((String) -> Void)? = nil
    /// Only for words held in the text.
    var explain: (() -> Void)? = nil
    /// Captures the Cast Map's state when a door leaves the map for the book.
    var onMapLeave: ((CastMapReturn) -> Void)? = nil
}

/// The card itself, without what it stands in.
struct PersonCardView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let card: PersonCard
    let people: BookPeople
    let doors: PersonDoors
    /// A page with a title of its own says the name there.
    var showsName = true
    /// Under the map: who they are and where they were last, always the same few lines high, so
    /// the map over it stays where it is.
    var extent = Extent.full
    /// The tie being asked about, before the others.
    var focus: PersonTie? = nil
    /// Room at the end of the name, for a close button there.
    var clear: CGFloat = 0
    enum Extent { case full, short }
    @State private var last: Mention?
    @State private var first: Mention?
    @State private var searched = false

    var body: some View {
        VStack(alignment: .leading, spacing: extent == .short ? 6 : 12) {
            if extent == .short { short } else { full }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(card.name) \(people.looks)") { await search() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("person.card")
    }

    @ViewBuilder private var full: some View {
        heading
        let ties = (focus.map { [$0] } ?? []) + card.ties.filter { $0.other != focus?.other }
        if !ties.isEmpty {
            VStack(alignment: .leading, spacing: 4) { ForEach(ties) { tie($0) } }
        }
        places
        actions
        Text(footnote).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var short: some View {
        if showsName { Text(card.name).font(.headline).accessibilityAddTraits(.isHeader).accessibilityIdentifier("person.name").padding(.trailing, clear) }
        if let focus {
            tie(focus)
        } else {
            Text(card.who ?? card.also ?? "Named in what you've read.")
                .font(.subheadline)
                .lineLimit(2, reservesSpace: true)
                .frame(minHeight: 44, alignment: .topLeading)
                .accessibilityIdentifier("person.who")
        }
        if let last {
            place(PersonCardLogic.lastTitle(last, label: people.label), last, quoted: true, id: "person.last")
        } else {
            row(searched ? "Not named before this page." : "Looking…", Excerpt(before: "", name: "", after: ""), leads: false)
                .foregroundStyle(.secondary)
                .accessibilityHidden(!searched)
        }
    }

    // MARK: Who

    private var heading: some View {
        VStack(alignment: .leading, spacing: 3) {
            if showsName {
                Text(card.name).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader).accessibilityIdentifier("person.name")
                    .padding(.trailing, clear)
            }
            if let book = card.book { Text("From \(book)").font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("person.book") }
            if let also = card.also { Text(also).font(.footnote).foregroundStyle(.secondary) }
            if let status = card.status {
                Button { if let place = card.statusPlace { doors.jump(place.locator, place.position) } } label: {
                    Text(status).font(.footnote.weight(.semibold)).foregroundStyle(Color.primary).frame(minHeight: card.statusPlace == nil ? 0 : 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(card.statusPlace == nil)
                .accessibilityIdentifier("person.status")
            }
            if let who = card.who { Text(who).font(.subheadline).lineSpacing(2).accessibilityIdentifier("person.who") }
            if let lately = card.lately { Text(lately).font(.subheadline).lineSpacing(2).foregroundStyle(.secondary).accessibilityIdentifier("person.lately") }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// "To Wren Halloway: works for · hired her, since Part 1". A tap goes to where it was told.
    private func tie(_ tie: PersonTie) -> some View {
        Button { open(tie) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(tie.kind.color).frame(width: 8, height: 8).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tie.lead).font(.subheadline.weight(.semibold))
                    Text(tie.words).font(.subheadline)
                    if let since = PersonCardLogic.sinceLine(tie, label: people.label) {
                        Text(since).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.primary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens where it was told")
        .accessibilityIdentifier("person.tie.\(tie.other)")
    }

    // MARK: Where

    @ViewBuilder private var places: some View {
        if card.isNew {
            if let first {
                place(PersonCardLogic.firstTitle(first, label: people.label), first, quoted: true, id: "person.first")
                if let last, last != first { place(PersonCardLogic.lastTitle(last, label: people.label), last, quoted: true, id: "person.last") }
            } else {
                Text(searched ? "Not named in what you've read so far." : "Looking through what you've read…")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("person.unknown")
            }
        } else {
            if let last { place(PersonCardLogic.lastTitle(last, label: people.label), last, quoted: true, id: "person.last") }
            if let first, first != last {
                place(PersonCardLogic.firstTitle(first, label: people.label), first, quoted: false, id: "person.first")
            } else if first == nil, let known = card.first, let line = section(known) {
                // The text isn't here, or not looked through yet: the section, as the server has it.
                Button { doors.jump(nil, known.position) } label: { row(line, nil) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("person.first")
            }
        }
    }

    private func section(_ known: PublicationWho.Appearance) -> String? {
        (known.label?.isEmpty == false ? known.label : people.label(known.position)).map { "First named in \($0)" }
    }

    /// A place in the book and the sentence there. On the very page being read it leads nowhere.
    @ViewBuilder private func place(_ title: String, _ mention: Mention, quoted: Bool, id: String) -> some View {
        if mention.onPage {
            row(title, quoted ? mention.excerpt : nil, leads: false).accessibilityElement(children: .combine).accessibilityIdentifier(id)
        } else {
            Button { doors.jump(people.text.map { mention.locator(revision: $0.revision) }, mention.position) } label: {
                row(title, quoted ? mention.excerpt : nil)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the page. Your place is kept.")
            .accessibilityIdentifier(id)
        }
    }

    private func row(_ title: String, _ words: Excerpt?, leads: Bool = true) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(words == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                if let words {
                    Text("\(Text(words.before))\(Text(words.name).fontWeight(.semibold))\(Text(words.after))")
                        .font(.subheadline)
                        .lineLimit(extent == .short ? 2 : typeSize.isAccessibilitySize ? 12 : 4, reservesSpace: extent == .short)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if leads { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true) }
        }
        .foregroundStyle(Color.primary)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    // MARK: Further

    private struct Way: Identifiable {
        var id: String
        var title: String
        var short: String
        var icon: String
        var go: () -> Void
    }

    private var ways: [Way] {
        var list: [Way] = []
        if let map = doors.map, !card.isNew, TieLogic.hasTies(card.name, in: people.ai.relations) {
            list.append(Way(id: "person.map", title: "See on Map", short: "Map", icon: "point.3.connected.trianglepath.dotted") { map(card.name) })
        }
        if let explain = doors.explain, card.isNew {
            list.append(Way(id: "person.explain", title: "Explain This", short: "Explain", icon: "sparkles", go: explain))
        }
        if let mentions = doors.mentions {
            list.append(Way(id: "person.mentions", title: "Find Every Mention", short: "Mentions", icon: "text.magnifyingglass") { mentions(card) })
        }
        if let ask = doors.ask {
            list.append(Way(id: "person.ask", title: "Ask About Them", short: "Ask", icon: "text.bubble") { ask(PersonCardLogic.question(card)) })
        }
        return list
    }

    /// As on a contact's card: a picture over a word, side by side; in full, one under the other,
    /// when the text is very large.
    @ViewBuilder private var actions: some View {
        let ways = self.ways
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 0) { ForEach(ways) { way in button(way) { Label(way.title, systemImage: way.icon).frame(minHeight: 44) } } }
        } else if !ways.isEmpty {
            HStack(spacing: 8) {
                ForEach(ways) { way in
                    button(way) {
                        VStack(spacing: 4) {
                            Image(systemName: way.icon).font(.body.weight(.medium)).frame(height: 22)
                            Text(way.short).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
            }
        }
    }

    private func button(_ way: Way, @ViewBuilder label: () -> some View) -> some View {
        Button(action: way.go) { label().contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .accessibilityLabel(way.title)
            .accessibilityIdentifier(way.id)
    }

    private var footnote: String {
        card.isNew ? "From the book's text on this device, up to your page."
            : "Only from what you've read. \(RecapLogic.attribution(people.ai.who?.model)); it can make mistakes."
    }

    // MARK: Looking it up

    private func search() async {
        guard let text = people.text, let spot = people.spot, let (cast, at) = people.cast(with: card) else {
            searched = people.looks > 0
            return
        }
        if card.isNew {
            let first = await text.first(at, of: cast, spot)
            guard !Task.isCancelled else { return }
            show { self.first = first; searched = true }
        }
        let last = await text.last(at, of: cast, spot)
        guard !Task.isCancelled else { return }
        show { self.last = last; searched = true }
        guard !card.isNew else { return }
        let first = await text.first(at, of: cast, spot)
        guard !Task.isCancelled else { return }
        show { self.first = first }
    }

    private func show(_ change: () -> Void) { withAnimation(.easeOut(duration: 0.15), change) }

    private func open(_ tie: PersonTie) {
        Task { if let (place, position) = await people.told(tie, of: card) { doors.jump(place, position) } }
    }
}

/// Who Is This?: the card beside the words held on iPad, in a low sheet on iPhone.
struct WhoIsThisCard: View {
    @Environment(\.dismiss) private var dismiss
    let words: String
    let people: BookPeople
    let doors: PersonDoors
    /// In a popover: as large as its words need. In a sheet: scrolls.
    let popover: Bool
    @State private var chosen: String?
    @State private var height: CGFloat = 300

    var body: some View {
        // Read here, so the card fills in when the names arrive.
        let cards = people.cards(for: words)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let card = cards.count == 1 ? cards.first : cards.first(where: { $0.name == chosen }) {
                    if cards.count > 1 {
                        Button { withAnimation(.snappy) { chosen = nil } } label: { Label("All Who It Could Be", systemImage: "chevron.left").font(.footnote.weight(.medium)).frame(minHeight: 44) }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("person.back")
                    }
                    PersonCardView(card: card, people: people, doors: doors, clear: popover ? 0 : 40).id(card.name)
                } else if cards.isEmpty {
                    nobody
                } else {
                    several(cards)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 16)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: popover ? 360 : nil, height: popover ? min(height, 560) : nil)
        .overlay(alignment: .topTrailing) {
            if !popover { CardCloseButton(id: "person.close") { dismiss() }.padding(.top, 10).padding(.trailing, 10) }
        }
        .task(id: people.known.count) { await people.look() }
        .task { await people.ai.loadRelations() }
    }

    private func several(_ cards: [PersonCard]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("It could be any of these").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 4)
            ForEach(cards, id: \.name) { card in
                Button { withAnimation(.snappy) { chosen = card.name } } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(card.name).font(.headline)
                            if let who = card.who { Text(who).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(Color.primary)
                    .frame(minHeight: 44)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("person.choose.\(card.name)")
                if card.name != cards.last?.name { Divider() }
            }
        }
    }

    private var nobody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("No Name Selected").font(.title3.weight(.semibold))
            Text("Hold just a name, and you'll see who it is.").font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("person.noname")
            if let explain = doors.explain {
                Button("Explain This", action: explain).glassButton().frame(minHeight: 44).accessibilityIdentifier("person.explain")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A person's card as a page of a sheet: from People and from Catch Up.
struct PersonPage: View {
    @Environment(\.readerSurface) private var surface
    let name: String
    let people: BookPeople
    let doors: PersonDoors

    var body: some View {
        let cards = people.cards(for: name)
        ScrollView {
            // A list says one name, so the first is the one meant.
            if let card = cards.first(where: { TieLogic.key($0.name) == TieLogic.key(name) }) ?? cards.first {
                PersonCardView(card: card, people: people, doors: doors, showsName: false)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
            } else {
                Text("Nothing is known about them yet.").font(.subheadline).foregroundStyle(.secondary).padding()
            }
        }
        .frame(maxWidth: .infinity)
        // A pushed page draws its own background, white over sepia otherwise.
        .background { if let surface { surface.ignoresSafeArea() } }
        .navigationTitle(cards.first?.name ?? name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
