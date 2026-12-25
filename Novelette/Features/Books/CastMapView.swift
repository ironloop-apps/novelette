import SwiftUI
import UIKit

// The Cast Map: who somebody is to the others. It opens on one person, the one asked about or the
// one this page is about, with the people around them and words on the lines; a tap puts somebody
// else in the middle. Everyone is its second side (CastMapEveryone.swift). Drawn from the saved
// connections and Who's Who, up to where the reader is, so it works offline and asks nobody
// anything. Full screen: moving the map must not pull a sheet down.

/// What the map is drawn from.
struct CastMapSource {
    var relations: PublicationRelations
    var who: PublicationWho?
    /// Who it opens on.
    var start: String? = nil
    /// The contents' name for a spine position.
    var label: (Int) -> String?

    var cast: Cast { CastMapLogic.cast(relations: relations, who: who) }

    /// nil while nobody is anything to anybody.
    static func make(relations: PublicationRelations?, who: PublicationWho?, start: String? = nil, label: @escaping (Int) -> String?) -> CastMapSource? {
        guard let relations = relations.map({ RelationsLogic.canonical($0, who: who) }) else { return nil }
        let source = CastMapSource(relations: relations, who: who, start: start, label: label)
        return CastMapLogic.worthAMap(source.cast) ? source : nil
    }
}

/// The way in, from Who's Who and the book's page.
struct CastMapRow: View {
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                Image(systemName: "point.3.filled.connected.trianglepath.dotted")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cast Map").font(.body.weight(.semibold)).foregroundStyle(Color.primary)
                    Text("Who is what to whom, so far").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("castmap.open")
    }
}

extension View {
    /// Presents the map over a reader's panel or a page, in the same colours. `doors`: where the
    /// cards on it lead; each closes the map first.
    func castMap(isPresented: Binding<Bool>, source: CastMapSource?, people: BookPeople?, doors: PersonDoors?) -> some View {
        modifier(CastMapPresenter(shown: isPresented, source: source, people: people, doors: doors))
    }

    /// A sheet over the map, in the page's colours: a cover's sheets take the window's own.
    fileprivate func mapSheet(_ surface: Color?, _ card: Color?, _ scheme: ColorScheme) -> some View {
        preferredColorScheme(surface == nil ? nil : scheme)
            .environment(\.readerSurface, surface)
            .environment(\.readerCard, card)
            .presentationBackground(surface ?? Color(.systemGroupedBackground))
    }
}

private struct CastMapPresenter: ViewModifier {
    @Environment(\.readerSurface) private var surface
    @Environment(\.readerCard) private var card
    @Environment(\.colorScheme) private var scheme
    @Binding var shown: Bool
    let source: CastMapSource?
    let people: BookPeople?
    let doors: PersonDoors?

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $shown) {
            if let source, let people, let doors {
                CastMapView(source: source, people: people, doors: doors)
                    // A cover takes the window's style, not the page's, as sheets do.
                    .preferredColorScheme(surface == nil ? nil : scheme)
                    .environment(\.readerSurface, surface)
                    .environment(\.readerCard, card)
                    .presentationBackground(surface ?? Color(.systemGroupedBackground))
            } else {
                // Character Connections went off, here or on another device, with the map open. A
                // full-screen cover can't be swiped away.
                NavigationStack {
                    ContentUnavailableView("The Cast Map Is Gone", systemImage: "point.3.connected.trianglepath.dotted",
                                           description: Text("Character Connections was turned off, or the book was started over."))
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { shown = false }.accessibilityIdentifier("castmap.done") } }
                }
                .preferredColorScheme(surface == nil ? nil : scheme)
                .presentationBackground(surface ?? Color(.systemGroupedBackground))
            }
        }
    }
}

/// The cast with its groups, worked out once for as long as the map is open.
struct MapCast: Sendable {
    var cast: Cast
    var groups: [PeopleGroup]
    /// Each person's place in `groups`.
    var groupOf: [Int?]

    init(_ cast: Cast) {
        self.cast = cast
        groups = PeopleGroups.make(cast)
        groupOf = PeopleGroups.index(groups, count: cast.people.count)
    }

    func place(of name: String?) -> Int? { name.flatMap { name in cast.people.firstIndex { TieLogic.key($0.name) == TieLogic.key(name) } } }
}

struct CastMapView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.readerSurface) private var surface
    @Environment(\.readerCard) private var cardColour

    let source: CastMapSource
    let people: BookPeople
    let doors: PersonDoors

    private enum Side: Hashable { case one, everyone }

    @State private var map: MapCast?
    @State private var side = Side.one
    /// Everybody who stood in the middle on the way here; the last does now.
    @State private var trail: [String] = []
    /// Whose line to the middle was tapped: the card says what is between them.
    @State private var tied: String?
    @State private var rest: [MapSpoke] = []
    @State private var showRest = false
    @State private var showCard = false
    /// VoiceOver reads everyone as a list, which says all the map shows.
    @State private var asList = UIAccessibility.isVoiceOverRunning

    private var centre: String? { trail.last }
    private var wide: Bool { sizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        NavigationStack {
            content
                .safeAreaInset(edge: .top, spacing: 0) { head }
                .themedBackground()
                // The map is no list: without a colour of its own the navigation stack paints white.
                .background { (surface ?? Color(.systemGroupedBackground)).ignoresSafeArea() }
                .navigationTitle(side == .one ? centre ?? "Cast Map" : "Cast Map")
                .modifier(CastSubtitle(text: source.label(source.relations.upto).map { "Up to \($0)" }))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { bar }
        }
        .background { keys }
        .sheet(isPresented: $showCard) { fullCard.mapSheet(surface, cardColour, scheme) }
        .sheet(isPresented: $showRest) { restList.mapSheet(surface, cardColour, scheme) }
        .task { await open() }
    }

    /// Who stands in the middle is settled once, before anything shows: the one asked for, or who
    /// this page is about. The page is asked for that, which takes a moment, but no longer.
    private func open() async {
        guard map == nil else { return }
        let relations = source.relations, who = source.who
        let made = await Task.detached(priority: .userInitiated) { MapCast(CastMapLogic.cast(relations: relations, who: who)) }.value
        let before = people.looks
        // Somebody's card has just looked.
        if source.start == nil || before == 0 { Task { await people.look() } }
        if source.start == nil {
            for _ in 0..<24 where people.looks == before { try? await Task.sleep(nanoseconds: 50_000_000) }
            if UIAccessibility.isVoiceOverRunning { side = .everyone }
        }
        guard !Task.isCancelled else { return }
        if let first = PersonMapLogic.centre(made.cast, asked: source.start, here: people.here) { trail = [made.cast.people[first].name] }
        withAnimation(.easeOut(duration: 0.2)) { map = made }
    }

    @ViewBuilder private var content: some View {
        if let map {
            switch side {
            case .one: onePerson(map)
            case .everyone:
                EveryoneView(map: map, source: source, here: people.here, wide: wide, asList: asList, card: { short($0) }) { name in
                    withAnimation(reduceMotion ? nil : .snappy) { side = .one }
                    move(to: name)
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: The bars

    private var head: some View {
        VStack(spacing: 2) {
            Picker("Shows", selection: $side) {
                Text("One Person").tag(Side.one)
                Text("Everyone").tag(Side.everyone)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 420)
            .accessibilityIdentifier("castmap.side")
            if side == .one { steps }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .frame(maxWidth: .infinity)
        .background { (surface ?? Color(.systemGroupedBackground)).ignoresSafeArea() }
    }

    /// The way here, each step a way back. The same height without one, so the map doesn't jump.
    @ViewBuilder private var steps: some View {
        if trail.count > 1 {
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(trail, id: \.self) { name in
                        if name != trail.first { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary).accessibilityHidden(true) }
                        Button { move(to: name) } label: {
                            Text(name)
                                .font(.footnote.weight(name == centre ? .semibold : .regular))
                                .foregroundStyle(name == centre ? Color.primary : Color.accentColor)
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(name == centre)
                        .accessibilityIdentifier("castmap.step.\(name)")
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        } else {
            Text("Tap somebody to put them in the middle.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
        }
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if side == .everyone {
                Button { withAnimation(reduceMotion ? nil : .snappy) { asList.toggle() } } label: {
                    Label(asList ? "Show Map" : "Show List", systemImage: asList ? "map" : "list.bullet")
                }
                .keyboardShortcut("l", modifiers: .command)
                .accessibilityIdentifier("castmap.mode")
            } else if trail.count > 1 {
                Button(action: back) { Label("Back to \(trail[trail.count - 2])", systemImage: "chevron.backward").labelStyle(.iconOnly) }
                    .keyboardShortcut("[", modifiers: .command)
                    .accessibilityIdentifier("castmap.back")
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }.accessibilityIdentifier("castmap.done")
        }
    }

    private var keys: some View {
        Button("Close") { if tied != nil { tied = nil } else { dismiss() } }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .accessibilityHidden(true)
    }

    private struct CastSubtitle: ViewModifier {
        let text: String?
        func body(content: Content) -> some View {
            if #available(iOS 26, *), let text { content.navigationSubtitle(text) } else { content }
        }
    }

    // MARK: One person

    /// The map with the card under it, or beside it on an iPad on its side.
    private func onePerson(_ map: MapCast) -> some View {
        GeometryReader { space in
            let beside = wide && space.size.width > space.size.height && space.size.width >= 900
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if let at = map.place(of: centre) {
                        OnePersonMap(map: map, relations: source.relations, centre: at, here: people.here, upto: people.upto, wide: wide, tied: tied,
                                     move: move, open: { if !beside { showCard = true } }, tie: { name in withAnimation(reduceMotion ? nil : .snappy) { tied = name } },
                                     more: { rest = $0; showRest = true }, menu: menu)
                    }
                    if !beside, let centre { foot(centre) }
                }
                if beside, let centre { column(centre) }
            }
        }
    }

    private func column(_ name: String) -> some View {
        HStack(spacing: 0) {
            Divider()
            ScrollView {
                PersonCardView(card: card(of: name), people: people, doors: cardDoors, focus: tie(from: name)).padding(20)
            }
            .id(name)
        }
        .frame(width: 320)
        .background { (cardColour ?? Color(.secondarySystemGroupedBackground)).opacity(0.5).ignoresSafeArea() }
    }

    private func foot(_ name: String) -> some View {
        short(name)
            .id(name)
            .transition(.opacity)
    }

    /// The few lines of a card that fit under the map; the rest is a tap away.
    private func short(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // At the largest text sizes the lines would leave the map no room: they are one tap away.
            if !typeSize.isAccessibilitySize || side == .everyone || tied != nil {
                PersonCardView(card: card(of: name), people: people, doors: cardDoors, showsName: side == .everyone, extent: .short, focus: tie(from: name),
                               clear: side == .everyone ? 40 : 0)
                    .padding(.top, 12)
            }
            Button { if side == .everyone { withAnimation(reduceMotion ? nil : .snappy) { side = .one }; move(to: name) } else { showCard = true } } label: {
                Text(side == .everyone ? "Put in the Middle" : "More About \(PeopleGroups.callName(name))")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .accessibilityIdentifier("castmap.card.more")
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 560)
        .background(cardColour ?? Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("castmap.card")
    }

    private var fullCard: some View {
        ScrollView {
            if let centre {
                PersonCardView(card: card(of: centre), people: people, doors: cardDoors, focus: tie(from: centre), clear: 40)
                    .padding(20)
            }
        }
        .overlay(alignment: .topTrailing) { CardCloseButton(id: "castmap.card.close") { showCard = false }.padding(10) }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// Who there was no room for around the middle.
    private var restList: some View {
        NavigationStack {
            List {
                Group {
                    ForEach(rest) { spoke in
                        Button { showRest = false; move(to: spoke.name) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(spoke.name).font(.headline).foregroundStyle(Color.primary)
                                Text(spoke.tie.words).font(.subheadline).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("castmap.rest.\(spoke.name)")
                    }
                }
                .readerCards()
            }
            .readerSurfaceInside()
            .navigationTitle("Also Tied to \(centre.map(PeopleGroups.callName) ?? "Them")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showRest = false }.accessibilityIdentifier("castmap.rest.done") } }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: Moving

    private func move(to name: String) {
        guard name != centre else { return }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.45)) {
            trail = PersonMapLogic.trail(trail, to: name)
            tied = nil
        }
        UIAccessibility.post(notification: .announcement, argument: "\(name) in the middle")
    }

    private func back() { if trail.count > 1 { move(to: trail[trail.count - 2]) } }

    // MARK: Cards

    /// The server's list has nearly everybody; somebody only named in a tie still has a card.
    private func card(of name: String) -> PersonCard {
        if let item = people.items.first(where: { TieLogic.key($0.name) == TieLogic.key(name) }) { return people.card(item) }
        return PersonCard(name: name, who: map.flatMap { map in map.place(of: name).flatMap { map.cast.people[$0].description } }, ties: [])
    }

    private func tie(from name: String) -> PersonTie? {
        guard side == .one, let tied else { return nil }
        return TieLogic.ties(of: name, in: source.relations, upto: people.upto).first { $0.other == tied }
    }

    /// This is the map already; the other ways are as from any card, once the sheet over the map has gone.
    private var cardDoors: PersonDoors {
        var doors = self.doors
        doors.map = nil
        guard showCard else { return doors }
        let on = self.doors
        func after(_ work: @escaping @MainActor () -> Void) {
            showCard = false
            Task { @MainActor in try? await Task.sleep(nanoseconds: 450_000_000); work() }
        }
        doors.jump = { place, position in after { on.jump(place, position) } }
        doors.mentions = on.mentions.map { go in { card in after { go(card) } } }
        doors.ask = on.ask.map { go in { question in after { go(question) } } }
        return doors
    }

    /// Holding a name.
    private func menu(_ name: String) -> MapMenu {
        let card = self.card(of: name), doors = self.doors
        return MapMenu(lastSeen: {
            Task {
                if let place = await people.lastSeen(card) { doors.jump(place, nil) } else { move(to: name) }
            }
        }, mentions: doors.mentions.map { go in { go(card) } }, ask: doors.ask.map { go in { go(PersonCardLogic.question(card)) } })
    }
}

/// What holding a name on the map offers.
struct MapMenu {
    var lastSeen: () -> Void
    var mentions: (() -> Void)?
    var ask: (() -> Void)?
}
