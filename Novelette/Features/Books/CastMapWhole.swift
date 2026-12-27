import SwiftUI
import UIKit

// The Cast Map's home: everybody and every line, however many there are, and the list of the same
// people. A tap says who or what it is, a tap on nothing puts that away, and what is at the foot stays
// where it is: the kinds of tie, the search, the list and the whole map again.

struct WholeMapPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.readerSurface) private var surface
    @Environment(\.readerCard) private var paper

    let map: MapCast
    /// As it is laid out; what is drawn is that for the room there is (`Looks.picture`).
    let picture: WholePicture
    let hands: MapHands
    let camera: CastCamera
    @Binding var chosen: MapChoice?
    @Binding var kinds: Set<RelationKind>
    /// The search, with the map's own state: Escape puts it away before anything else.
    @Binding var query: String
    let typing: FocusState<Bool>.Binding

    @State private var cardHeight: CGFloat = 0
    @State private var barHeight: CGFloat = 110
    @State private var looks = Looks()

    private var cast: Cast { map.cast }
    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    private var page: Set<Int> { Set(hands.people.here.page.compactMap { map.place(of: $0) }) }

    var body: some View {
        GeometryReader { space in
            let beside = MapChosenCard.goesBeside(space.size.width)
            ZStack(alignment: .bottom) {
                // The keyboard comes up over the map, not into it.
                VStack(spacing: 0) {
                    GeometryReader { room in whole(looks.picture(picture, in: room.size), beside: beside) }
                    Color.clear.frame(height: barHeight)
                }
                .ignoresSafeArea(.keyboard, edges: .bottom)
                VStack(spacing: 0) {
                    if searching { results } else { Spacer(minLength: 0) }
                    MapBar(kinds: $kinds, query: $query, typing: typing, cast: cast, onPage: !page.isEmpty, list: { typing.wrappedValue = false; hands.open(.list) }, whole: all)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
                }
            }
        }
        .background { keys }
    }

    // MARK: The picture

    private func whole(_ picture: WholePicture, beside: Bool) -> some View {
        let look = looks.look(picture, chosen: chosen, kinds: kinds) { hands.ties(of: cast.people[$0].name) }
        let covered = chosen == nil ? UIEdgeInsets.zero : beside ? UIEdgeInsets(top: 0, left: 0, bottom: 0, right: MapChosenCard.width + 12) : UIEdgeInsets(top: 0, left: 0, bottom: cardHeight, right: 0)
        return ZStack {
            WholeCanvas(picture: picture, look: look, camera: camera, chosen: chosen, page: page, surface: surface ?? Color(.systemGroupedBackground))
            CastScroll(size: CGSize(width: picture.map.size.width, height: picture.map.size.height), fit: picture.fit, camera: camera, covered: covered, aim: aim(picture, look), still: reduceMotion,
                       tapped: { tapped($0, picture, look) }, held: { held($0, picture, look) })
                .accessibilityHidden(true)
            WholeNames(picture: picture, look: look, camera: camera, chosen: chosen, page: page, choose: { choose(.person($0)) }, open: open)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .background { SheetHold().accessibilityHidden(true) }
        .overlay(alignment: beside ? .topTrailing : .bottom) {
            if let chosen, !searching {
                card(chosen, beside: beside)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                    .transition(reduceMotion ? .opacity : .move(edge: beside ? .trailing : .bottom).combined(with: .opacity))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("castmap.everyone")
    }

    @ViewBuilder private func card(_ choice: MapChoice, beside: Bool) -> some View {
        Group {
            switch choice {
            case .person(let i):
                let name = cast.people[i].name
                MapChosenCard(card: hands.card(of: name, on: map), hands: hands, beside: beside, closeUp: { hands.open(.closeUp(name)) }, close: { if chosen == choice { choose(nil) } })
            case .tie(let i):
                MapTieCard(a: cast.ties[i].a, b: cast.ties[i].b, map: map, hands: hands, beside: beside, choose: { choose(.person($0)) }, close: { if chosen == choice { choose(nil) } })
                    .frame(width: beside ? MapChosenCard.width : nil)
            }
        }
        // A new card, not the old one with another drag on it.
        .id(choice)
        .padding(beside ? [.vertical, .trailing] : [], beside ? 12 : 0)
    }

    // MARK: Hands

    private func tapped(_ p: CGPoint, _ picture: WholePicture, _ look: MapLook) -> CastScrollView.Tapped {
        typing.wrappedValue = false
        switch picture.touched(p, look, camera) {
        case .person(let i)?:
            return .now { choose(.person(i)) }
        case .tie(let i)?: return .later { choose(.tie(i)) }
        case .group(let g)?: return .later { open(g) }
        case nil: return .later { choose(nil) }
        }
    }

    /// Who is chosen and who is lit with them, to be seen beside the card.
    private func aim(_ picture: WholePicture, _ look: MapLook) -> CastScrollView.Aim? {
        guard let chosen, let subject = look.subject(picture, chosen: chosen, page: page) else { return nil }
        let (map, plates, levels) = (picture.map, picture.plates, look.names)
        return CastScrollView.Aim(choice: chosen, subject: subject) { room, now in
            let (sight, seen) = MapSight.showing(subject, on: map, plates: plates, levels: levels, room: room, from: now)
            return seen.isEmpty ? nil : sight
        }
    }

    private func held(_ p: CGPoint, _ picture: WholePicture, _ look: MapLook) -> CastScrollView.Held? {
        guard case .person(let i)? = picture.touched(p, look, camera) else { return nil }
        let name = cast.people[i].name
        return CastScrollView.Held(name: name, at: camera.onScreen(picture.map.places[i]), menu: hands.menu(name, on: map))
    }

    private func choose(_ choice: MapChoice?) {
        guard choice != chosen else { return }
        withAnimation(reduceMotion ? nil : .snappy) { chosen = choice }
    }

    /// A group's name: near it.
    private func open(_ area: Int) { camera.fly(to: picture.raw.areas[area].rect) }

    /// The whole map again, and nobody chosen.
    private func all() {
        query = ""
        typing.wrappedValue = false
        choose(nil)
        camera.fit()
    }

    private func found(_ i: Int) {
        query = ""
        typing.wrappedValue = false
        let already = chosen == .person(i)
        choose(.person(i))
        camera.fly(to: picture.raw.places[i], chosen: already)
    }

    private var results: some View {
        let found = EveryoneLogic.search(query, cast, who: hands.source.who)
        return List {
            Group { ForEach(found, id: \.self) { i in MapPersonRow(cast: cast, person: i, leads: false) { self.found(i) } } }.readerCards()
        }
        .readerSurfaceInside()
        .scrollDismissesKeyboard(.immediately)
        .overlay { if found.isEmpty { ContentUnavailableView.search(text: query) } }
        .accessibilityIdentifier("castmap.results")
    }

    /// Zoom from a keyboard.
    private var keys: some View {
        Group {
            Button("Zoom In") { camera.zoom(by: 1.4) }.keyboardShortcut("+", modifiers: .command)
            Button("Zoom In") { camera.zoom(by: 1.4) }.keyboardShortcut("=", modifiers: .command)
            Button("Zoom Out") { camera.zoom(by: 1 / 1.4) }.keyboardShortcut("-", modifiers: .command)
            Button("Search") { typing.wrappedValue = true }.keyboardShortcut("f", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    /// The last picture and look: for a frame of the map there is nothing to work out.
    @MainActor
    final class Looks {
        private struct Key: Equatable { var picture: UUID; var fit: WholeMap.Fit; var chosen: MapChoice?; var kinds: Set<RelationKind> }
        private var key: Key?
        private var made: MapLook?
        private var room = CGSize.zero
        private var fitted: WholePicture?

        func picture(_ picture: WholePicture, in room: CGSize) -> WholePicture {
            if let fitted, fitted.id == picture.id, room == self.room { return fitted }
            let new = picture.fitted(to: room)
            (fitted, self.room) = (new, room)
            return new
        }

        func look(_ picture: WholePicture, chosen: MapChoice?, kinds: Set<RelationKind>, told: (Int) -> [PersonTie]) -> MapLook {
            let key = Key(picture: picture.id, fit: picture.fit, chosen: chosen, kinds: kinds)
            if let made, key == self.key { return made }
            var ties: [PersonTie] = []
            if case .person(let i)? = chosen { ties = told(i) }
            let look = MapLook(picture, chosen: chosen, kinds: kinds, told: ties)
            self.key = key
            made = look
            return look
        }
    }
}

/// The people and the groups for VoiceOver, Voice Control and Switch Control, where the map came to rest;
/// touches go to the map below.
private struct WholeNames: View {
    let picture: WholePicture
    let look: MapLook
    let camera: CastCamera
    let chosen: MapChoice?
    let page: Set<Int>
    let choose: (Int) -> Void
    let open: (Int) -> Void

    var body: some View {
        GeometryReader { space in
            let screen = CGRect(origin: .zero, size: space.size)
            if let spot = camera.settled {
                ForEach(Array(picture.cast.people.enumerated()), id: \.offset) { i, person in
                    let at = place(picture.map.places[i], spot)
                    if screen.contains(at) {
                        let own = room(i, at, spot)
                        Color.clear
                            .frame(width: own.width, height: own.height)
                            .accessibilityElement()
                            .accessibilityLabel(person.name)
                            .accessibilityValue(CastMapLogic.summary(of: i, in: picture.cast) + (page.contains(i) ? ", on this page" : ""))
                            .accessibilityAddTraits(chosen == .person(i) ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { choose(i) }
                            .accessibilityIdentifier("castmap.name.\(person.name)")
                            .position(x: own.midX, y: own.midY)
                    }
                }
                ForEach(Array(picture.labels.enumerated()), id: \.offset) { i, label in
                    let at = place(label.at, spot), name = picture.groups[picture.map.areas[i].group].name
                    let middle = CGPoint(x: at.x, y: at.y - CGFloat(label.radius * NameLevels.growth(Double(spot.scale)) + label.size.height / 2) - 2)
                    if CastDrawingStyle.shown(look.labels[i], at: Double(spot.scale)) > 0, screen.contains(middle) {
                        Color.clear
                            .frame(width: CGFloat(label.size.width), height: CGFloat(label.size.height))
                            .accessibilityElement()
                            .accessibilityLabel(name)
                            .accessibilityHint("Goes nearer")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { open(i) }
                            .accessibilityIdentifier("castmap.group.\(name)")
                            .position(middle)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// The dot, and the name where it is written.
    private func room(_ i: Int, _ at: CGPoint, _ spot: CastCamera.Spot) -> CGRect {
        let side = max(24, 2 * CGFloat(picture.radii[i])), dot = CGRect(x: at.x - side / 2, y: at.y - side / 2, width: side, height: side)
        guard CastDrawingStyle.shown(look.names[i], at: Double(spot.scale)) > 0 else { return dot }
        return dot.union(NameLevels.rect(picture.sizes[i], under: MapShape.Point(x: Double(at.x), y: Double(at.y)), radius: picture.radii[i] * NameLevels.growth(Double(spot.scale))).cgRect)
    }

    private func place(_ p: MapShape.Point, _ spot: CastCamera.Spot) -> CGPoint {
        CGPoint(x: CGFloat(p.x) * spot.scale + spot.origin.x, y: CGFloat(p.y) * spot.scale + spot.origin.y)
    }
}

/// What is between two people, from their line; each of them is a tap away.
private struct MapTieCard: View {
    @Environment(\.readerCard) private var paper
    let a: Int
    let b: Int
    let map: MapCast
    let hands: MapHands
    let beside: Bool
    let choose: (Int) -> Void
    let close: () -> Void

    var body: some View {
        let one = map.cast.people[a].name, other = map.cast.people[b].name
        let tie = hands.ties(of: one).first { TieLogic.key($0.other) == TieLogic.key(other) }
        // "Works for" runs one way: said from the one who does.
        let turned = tie?.outgoing == false, from = turned ? other : one, to = turned ? one : other
        VStack(alignment: .leading, spacing: 4) {
            Text("\(from) and \(PeopleGroups.inSentence(to))").font(.headline).fixedSize(horizontal: false, vertical: true).padding(.trailing, 36).accessibilityAddTraits(.isHeader)
            if let tie {
                Button { told(tie, one) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(tie.kind.color).frame(width: 8, height: 8).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(tie.words).font(.subheadline)
                            if let since = PersonCardLogic.sinceLine(tie, label: hands.people.label) { Text(since).font(.caption).foregroundStyle(.secondary) }
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .foregroundStyle(Color.primary)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Opens where it was told")
                .accessibilityIdentifier("castmap.tie")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) { person(a); person(b) }
                VStack(alignment: .leading, spacing: 0) { person(a); person(b) }
            }
        }
        .padding(16)
        .frame(maxWidth: 560, alignment: .leading)
        .overlay(alignment: .topTrailing) { CardCloseButton(id: "castmap.card.close", action: close).padding(4) }
        .background(paper ?? Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 3)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("castmap.card")
        .cardPull(beside: beside, close: close)
    }

    private func person(_ i: Int) -> some View {
        Button { choose(i) } label: {
            Text(PeopleGroups.callName(map.cast.people[i].name)).font(.subheadline.weight(.semibold)).lineLimit(1).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .accessibilityLabel(map.cast.people[i].name)
        .accessibilityIdentifier("castmap.tie.\(map.cast.people[i].name)")
    }

    private func told(_ tie: PersonTie, _ name: String) {
        Task { if let (place, position) = await hands.people.told(tie, of: hands.card(of: name, on: map)) { hands.doors.jump(place, position) } }
    }
}

// MARK: The foot of the page

/// The kinds of tie, and under them the search, the list and the whole map: within reach of a thumb, and
/// each always at the same place.
struct MapBar: View {
    @Environment(\.readerCard) private var paper
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var kinds: Set<RelationKind>
    @Binding var query: String
    let typing: FocusState<Bool>.Binding
    let cast: Cast
    /// Somebody of this page is on the map: what their ring means is said with the kinds.
    let onPage: Bool
    /// nil on the list itself.
    var list: (() -> Void)? = nil
    var whole: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 2) {
            legend
            HStack(spacing: 8) {
                search
                if let list { button("Everyone as a List", "list.bullet", "castmap.list.open", list).keyboardShortcut("l", modifiers: .command) }
                if let whole { button("Whole Map", "arrow.up.left.and.down.right.magnifyingglass", "castmap.fit", whole).keyboardShortcut("0", modifiers: .command) }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .readerFieldBar()
    }

    private func button(_ title: String, _ icon: String, _ id: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            Label(title, systemImage: icon).labelStyle(.iconOnly).font(.body.weight(.medium)).frame(width: 44, height: 44)
                .background(Color.secondary.opacity(0.14), in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .accessibilityIdentifier(id)
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search \(cast.people.count) People", text: $query)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused(typing)
                .accessibilityIdentifier("castmap.search")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -12)
                .accessibilityLabel("Clear")
                .accessibilityIdentifier("castmap.search.clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color.secondary.opacity(0.14), in: Capsule())
    }

    /// What the lines mean, and a filter: picking kinds shows only those.
    private var legend: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if onPage {
                    HStack(spacing: 6) {
                        Circle().strokeBorder(Color.accentColor, lineWidth: 2).frame(width: 12, height: 12)
                        Text("On This Page").font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.trailing, 4)
                    .accessibilityElement(children: .combine)
                }
                ForEach(CastMapLogic.legend(cast), id: \.self) { kind in chip(kind) }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
    }

    private func chip(_ kind: RelationKind) -> some View {
        let on = kinds.contains(kind)
        return Button {
            withAnimation(reduceMotion ? nil : .snappy) {
                if on { kinds.remove(kind) } else { kinds.insert(kind) }
            }
        } label: {
            HStack(spacing: 6) {
                MapLine(from: CGPoint(x: 0, y: 4), to: CGPoint(x: 18, y: 4))
                    .stroke(kind.color, style: CastDrawingStyle.stroke(kind, width: 2.5))
                    .frame(width: 18, height: 8)
                Text(kind.sectionTitle).font(.footnote.weight(.medium)).foregroundStyle(Color.primary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(kind.color.opacity(on ? 0.22 : 0), in: Capsule())
            .background(paper ?? Color(.secondarySystemGroupedBackground), in: Capsule())
            .overlay(Capsule().strokeBorder(on ? kind.color : Color.secondary.opacity(0.25), lineWidth: on ? 1.5 : 1))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(kind.sectionTitle)
        .accessibilityHint("Shows only the connections picked here")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("castmap.kind.\(kind.rawValue)")
    }
}

// MARK: The list

struct MapPersonRow: View {
    let cast: Cast
    let person: Int
    /// To a page of its own.
    var leads = true
    let go: () -> Void

    var body: some View {
        let one = cast.people[person]
        Button(action: go) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(one.name).font(.headline).foregroundStyle(Color.primary)
                    if let description = one.description, !description.isEmpty {
                        Text(description).font(.subheadline).foregroundStyle(Color.primary)
                    }
                    Text(CastMapLogic.summary(of: person, in: cast)).font(.caption).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if leads { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(leads ? "Shows them and their people" : "Shows them on the map")
        .accessibilityIdentifier("castmap.row.\(one.name)")
    }
}

/// Everybody in words: the groups first, then this chapter's people, then group by group.
struct MapListPage: View {
    @Environment(\.readerCard) private var paper
    @Environment(\.dynamicTypeSize) private var typeSize
    let map: MapCast
    let hands: MapHands
    let wide: Bool
    @Binding var kinds: Set<RelationKind>
    @State private var query = ""
    @FocusState private var typing: Bool

    private var cast: Cast { map.cast }

    var body: some View {
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        let found = searching ? EveryoneLogic.search(query, cast, who: hands.source.who) : []
        let near = EveryoneLogic.inThisChapter(cast, here: hands.people.here)
        List {
            Group {
                if searching {
                    ForEach(found, id: \.self) { i in row(i) }
                } else {
                    if kinds.isEmpty, !map.groups.isEmpty { groups(near) }
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.people, id: \.self) { i in row(i) }
                        } header: {
                            Text(section.title).textCase(nil)
                        }
                    }
                }
            }
            .readerCards()
        }
        .readerSurfaceInside()
        .scrollDismissesKeyboard(.immediately)
        .overlay { if searching, found.isEmpty { ContentUnavailableView.search(text: query) } }
        .accessibilityIdentifier("castmap.list")
        .safeAreaInset(edge: .bottom, spacing: 0) { MapBar(kinds: $kinds, query: $query, typing: $typing, cast: cast, onPage: false) }
    }

    private var sections: [PeopleSection] {
        let tied = Set(cast.ties.filter { CastMapLogic.drawn($0, picked: kinds) != nil }.flatMap { [$0.a, $0.b] })
        return EveryoneLogic.sections(cast, groups: map.groups, here: hands.people.here).compactMap { section in
            let people = kinds.isEmpty ? section.people : section.people.filter(tied.contains)
            return people.isEmpty ? nil : PeopleSection(title: section.title, people: people)
        }
    }

    private func row(_ i: Int) -> some View {
        let name = cast.people[i].name
        return MapPersonRow(cast: cast, person: i) { hands.open(.closeUp(name)) }.contextMenu { MapMenuItems(menu: hands.menu(name, on: map)) }
    }

    private func groups(_ near: Set<Int>) -> some View {
        let least: CGFloat = typeSize.isAccessibilitySize ? 300 : wide ? 210 : 150
        return Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: least), spacing: 10)], spacing: 10) {
                ForEach(EveryoneLogic.bubbles(cast, groups: map.groups, here: hands.people.here).filter { group in map.groups.contains { $0.name == group.title } }) { group in
                    tile(group, near: group.people.filter(near.contains).count)
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        } header: {
            Text("Groups").textCase(nil)
        }
    }

    private func tile(_ group: PeopleSection, near: Int) -> some View {
        let colour = map.groups.firstIndex { $0.name == group.title }.map(CastDrawingStyle.shade) ?? .secondary
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return Button { hands.open(.group(group.title)) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(group.title).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                Text(near > 0 ? "\(group.people.count) people, \(near) in this chapter" : "\(group.people.count) people").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .foregroundStyle(Color.primary)
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 60, maxHeight: .infinity, alignment: .topLeading)
            .background(colour.opacity(near > 0 ? 0.32 : 0.17), in: shape)
            .background(paper ?? Color(.secondarySystemGroupedBackground), in: shape)
            .contentShape(shape)
        }
        // More than one button in a row of the list.
        .buttonStyle(.borderless)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("castmap.tile.\(group.title)")
    }
}

/// One group's people, and the way to its place on the map.
struct MapGroupPage: View {
    let map: MapCast
    let name: String
    let hands: MapHands
    let show: (String) -> Void

    var body: some View {
        List {
            Group {
                Section {
                    Button { show(name) } label: { Label("Show on the Map", systemImage: "point.3.connected.trianglepath.dotted").frame(minHeight: 44) }
                        .accessibilityIdentifier("castmap.group.show")
                }
                Section {
                    ForEach(map.groups.first { $0.name == name }?.members ?? [], id: \.self) { i in
                        MapPersonRow(cast: map.cast, person: i) { hands.open(.closeUp(map.cast.people[i].name)) }
                            .contextMenu { MapMenuItems(menu: hands.menu(map.cast.people[i].name, on: map)) }
                    }
                }
            }
            .readerCards()
        }
        .readerSurfaceInside()
        .accessibilityIdentifier("castmap.group")
    }
}
