import SwiftUI
import UIKit

// The Cast Map: everybody met so far and what they are to each other. It is one map, the whole one
// (CastMapWhole.swift); everything else is a step from it with a Back: one person's people close up
// (CastMapOnePerson.swift), the list, a group, a whole card. Drawn from the saved connections and
// People, up to where the reader is, so it works offline and asks nobody anything.

/// What the map is drawn from.
struct CastMapSource {
    var relations: PublicationRelations
    var who: PublicationWho?
    /// Who it opens on; nil: the whole map.
    var start: String? = nil
    /// Where the map was left on a look-up visit, to open again as it was.
    var restore: CastMapReturn? = nil
    /// The contents' name for a spine position.
    var label: (Int) -> String?
    /// Where everybody stood the last time, and how that is kept.
    var homes: () -> [String: WholeMap.Home] = { [:] }
    var keep: ([String: WholeMap.Home]) -> Void = { _ in }

    var cast: Cast { CastMapLogic.cast(relations: relations, who: who) }

    /// nil while nobody is anything to anybody.
    static func make(relations: PublicationRelations?, who: PublicationWho?, start: String? = nil, label: @escaping (Int) -> String?) -> CastMapSource? {
        guard let relations = relations.map({ RelationsLogic.canonical($0, who: who) }) else { return nil }
        let source = CastMapSource(relations: relations, who: who, start: start, label: label)
        return CastMapLogic.worthAMap(source.cast) ? source : nil
    }
}

extension View {
    /// Presents the map over a reader's panel or a page, in the same colours. `doors`: where the
    /// cards on it lead; each closes the map first. `none`: asked for, and there is none yet.
    func castMap(isPresented: Binding<Bool>, source: CastMapSource?, people: BookPeople?, doors: PersonDoors?,
                 none: Binding<Bool> = .constant(false), onLeave: ((CastMapReturn) -> Void)? = nil) -> some View {
        modifier(CastMapPresenter(shown: isPresented, source: source, people: people, doors: doors, none: none, onLeave: onLeave))
    }

    /// A sheet over the map, in the page's colours.
    fileprivate func mapSheet(_ surface: Color?, _ card: Color?, _ scheme: ColorScheme) -> some View {
        preferredColorScheme(surface == nil ? nil : scheme)
            .environment(\.readerSurface, surface)
            .environment(\.readerCard, card)
            .presentationBackground(surface ?? Color(.systemGroupedBackground))
    }
}

/// A large sheet: it closes with a drag down on its bar, a tap beside it, Done, and Esc once nothing
/// else is open on it. A drag on
/// what is under the bar is never the sheet's (CastScrollView, `mapDrag`, SheetHold).
private struct CastMapPresenter: ViewModifier {
    @Environment(\.readerSurface) private var surface
    @Environment(\.readerCard) private var card
    @Environment(\.colorScheme) private var scheme
    @Binding var shown: Bool
    let source: CastMapSource?
    let people: BookPeople?
    let doors: PersonDoors?
    @Binding var none: Bool
    let onLeave: ((CastMapReturn) -> Void)?

    func body(content: Content) -> some View {
        content.alert("No Cast Map Yet", isPresented: $none) { Button("OK") {} } message: {
            Text("It comes once somebody in what you've read is something to somebody else.")
        }
        .sheet(isPresented: $shown) {
            Group {
                if let source, let people, let doors {
                    CastMapView(source: source, people: people, doors: doors, onLeave: onLeave)
                } else {
                    // The Cast Map went off, here or on another device, with the map open.
                    NavigationStack {
                        ContentUnavailableView("The Cast Map Is Gone", systemImage: "point.3.connected.trianglepath.dotted",
                                               description: Text("It was turned off, or the book was started over."))
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { shown = false }.accessibilityIdentifier("castmap.done") } }
                    }
                }
            }
            .mapSheet(surface, card, scheme)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .modifier(MapSheetSize())
        }
    }
}

/// On an iPad as large as the window lets a sheet be, with a little of the page left to tap.
private struct MapSheetSize: ViewModifier {
    @State private var window = WindowSize.now

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.background { WindowSize { window = $0 } }.presentationSizing(Large(window: window))
        } else {
            content
        }
    }

    @available(iOS 18, *)
    private struct Large: PresentationSizing {
        let window: CGSize
        func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
            ProposedViewSize(width: min(window.width - 72, 1240), height: window.height - 56)
        }
    }
}

/// Says how large the window is, now and when it turns.
private struct WindowSize: UIViewRepresentable {
    let changed: (CGSize) -> Void

    @MainActor static var now: CGSize {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow?.bounds.size ?? CGSize(width: 820, height: 1180)
    }

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.changed = changed }

    final class Probe: UIView {
        var changed: ((CGSize) -> Void)?
        private var last = CGSize.zero

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let size = window?.bounds.size, size != last else { return }
            last = size
            DispatchQueue.main.async { [weak self] in self?.changed?(size) }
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

/// A step from the whole map.
enum MapStep: Hashable {
    /// One person in the middle and their people around them.
    case closeUp(String)
    case list
    case group(String)
    case card(String)

    init(_ step: CastMapReturn.Step) {
        switch step {
        case .closeUp(let name): self = .closeUp(name)
        case .list: self = .list
        case .group(let name): self = .group(name)
        case .card(let name): self = .card(name)
        }
    }

    var coreStep: CastMapReturn.Step {
        switch self {
        case .closeUp(let name): return .closeUp(name)
        case .list: return .list
        case .group(let name): return .group(name)
        case .card(let name): return .card(name)
        }
    }
}

struct CastMapView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let source: CastMapSource
    let people: BookPeople
    let doors: PersonDoors
    var onLeave: ((CastMapReturn) -> Void)? = nil

    @State private var map: MapCast?
    @State private var picture: WholePicture?
    @State private var drawing: Task<Void, Never>?
    /// The way from the whole map to here. Back is the system's: it finds every page as it was left.
    @State private var path: [MapStep]
    @State private var camera = CastCamera()
    @State private var chosen: MapChoice?
    /// Who is chosen in each close-up, by whose close-up it is.
    @State private var closeUps: [String: String]
    @State private var kinds: Set<RelationKind>
    @State private var query = ""
    @FocusState private var typing: Bool

    init(source: CastMapSource, people: BookPeople, doors: PersonDoors, onLeave: ((CastMapReturn) -> Void)? = nil) {
        self.source = source
        self.people = people
        self.doors = doors
        self.onLeave = onLeave
        let restore = source.restore
        // The list says to VoiceOver all that the map shows.
        let voice: [MapStep] = UIAccessibility.isVoiceOverRunning ? [.list] : []
        _path = State(initialValue: restore?.path.map { MapStep($0) } ?? source.start.map { [.closeUp($0)] } ?? voice)
        _closeUps = State(initialValue: restore?.closeUps ?? [:])
        _kinds = State(initialValue: restore?.kinds ?? [])
    }

    private var wide: Bool { sizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad }
    private var hands: MapHands { MapHands(source: source, people: people, doors: leavingDoors, path: $path) }

    var body: some View {
        NavigationStack(path: $path) {
            MapPage(title: "Cast Map", upto: upto, done: { dismiss() }) {
                if let map, let picture {
                    WholeMapPage(map: map, picture: picture, hands: hands, camera: camera, chosen: $chosen, kinds: $kinds,
                                 query: $query, typing: $typing)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationDestination(for: MapStep.self) { step in page(step) }
        }
        .background { keys }
        .task { await open() }
        .onChange(of: path) { old, new in
            // A close-up opens with nobody chosen; one that is gone back to is as it was left.
            if new.count > old.count, case .closeUp(let name)? = new.last, !old.contains(.closeUp(name)) { closeUps[name] = nil }
        }
        .onChange(of: typeSize) { draw() }
        // People learnt more while it was open: the picture and the cards say the same.
        .onChange(of: source.relations) { draw() }
        .onChange(of: source.who) { draw() }
    }

    @ViewBuilder private func page(_ step: MapStep) -> some View {
        MapPage(title: title(step), upto: upto, done: { dismiss() }) {
            if let map {
                switch step {
                case .closeUp(let name): CloseUpPage(map: map, name: name, hands: hands, wide: wide, chosen: Binding(get: { closeUps[name] }, set: { closeUps[name] = $0 }))
                case .list: MapListPage(map: map, hands: hands, wide: wide, kinds: $kinds)
                case .group(let name): MapGroupPage(map: map, name: name, hands: hands) { show(group: $0) }
                case .card(let name): MapCardPage(name: name, map: map, hands: hands)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func title(_ step: MapStep) -> String {
        switch step {
        case .closeUp(let name), .card(let name): return map?.place(of: name).map { map?.cast.people[$0].name ?? name } ?? name
        case .list: return "Everyone"
        case .group(let name): return name
        }
    }

    private var upto: String? { source.label(source.relations.upto).map { "Up to \($0)" } }

    private var keys: some View {
        Group {
            Button("Close") { escape() }.keyboardShortcut(.cancelAction)
            Button("Back") { if !path.isEmpty { path.removeLast() } }.keyboardShortcut("[", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    /// One step at a time: what is open on the map first, the map last.
    private func escape() {
        switch CastMapEscape.next(searching: typing || !query.isEmpty, path: path.map(\.coreStep), closeUps: closeUps, chosen: chosen != nil) {
        case .search: query = ""; typing = false
        case .closeUpChoice(let name): withAnimation(reduceMotion ? nil : .snappy) { closeUps[name] = nil }
        case .page: path.removeLast()
        case .choice: withAnimation(reduceMotion ? nil : .snappy) { chosen = nil }
        case .close: dismiss()
        }
    }

    // MARK: Opening

    private func open() async {
        guard map == nil else { return }
        let relations = source.relations, who = source.who, kept = source.homes(), wide = self.wide, letters = MapLetters()
        // Who is on this page, for the marks. Somebody's card has just looked.
        if source.start == nil || people.looks == 0 { Task { await people.look() } }
        let (made, picture) = await Task.detached(priority: .userInitiated) { () -> (MapCast, WholePicture) in
            let made = MapCast(CastMapLogic.cast(relations: relations, who: who))
            return (made, WholePicture(made, kept: kept, wide: wide, letters: letters))
        }.value
        guard !Task.isCancelled else { return }
        source.keep(picture.map.homes)
        if let restore = source.restore {
            chosen = choice(of: restore, in: made.cast)
            closeUps = restore.chosenCloseUps(in: made.cast)
            // Before the map is there: it opens at that place rather than moving to it.
            camera.start = restore.spot.map {
                CastCamera.Spot(scale: CGFloat($0.scale), origin: CGPoint(x: $0.originX, y: $0.originY), view: CGSize(width: $0.viewWidth, height: $0.viewHeight))
            }
        } else if let start = source.start {
            // The one asked for stands out on the whole map too, when Back leads there.
            if let i = made.place(of: start) { chosen = .person(i) } else { path = [] }
        }
        withAnimation(.easeOut(duration: 0.2)) { map = made; self.picture = picture }
        // Meanwhile the text was made larger, or there is more to draw.
        if MapLetters() != letters || source.relations != relations || source.who != who { draw() }
    }

    /// Who or what was chosen, on a map that may be another one by now.
    private func choice(of left: CastMapReturn, in cast: Cast) -> MapChoice? {
        switch left.chosen {
        case .person(let name)?: return left.personIndex(named: name, in: cast).map { .person($0) }
        case .tie(let a, let b)?: return left.tieIndex(between: a, and: b, in: cast).map { .tie($0) }
        case nil: return nil
        }
    }

    /// The doors that lead to a page say first how the map was left.
    private var leavingDoors: PersonDoors {
        var out = doors
        let jump = doors.jump
        out.jump = { place, position in
            onLeave?(snapshot())
            jump(place, position)
        }
        if let mentions = doors.mentions {
            out.mentions = { card in
                onLeave?(snapshot())
                mentions(card)
            }
        }
        return out
    }

    private func snapshot() -> CastMapReturn {
        let choice: CastMapReturn.Choice? = chosen.flatMap { c in
            guard let cast = map?.cast else { return nil }
            switch c {
            case .person(let i):
                return cast.people.indices.contains(i) ? .person(cast.people[i].name) : nil
            case .tie(let i):
                guard cast.ties.indices.contains(i) else { return nil }
                let tie = cast.ties[i]
                return .tie(cast.people[tie.a].name, cast.people[tie.b].name)
            }
        }
        // Not looked at since it was opened again on a step from it: still where it was to open.
        let spot = (camera.settled ?? camera.start).map {
            CastMapReturn.Spot(scale: Double($0.scale), originX: Double($0.origin.x), originY: Double($0.origin.y),
                               viewWidth: Double($0.view.width), viewHeight: Double($0.view.height))
        }
        return CastMapReturn(spot: spot, chosen: choice, path: path.map(\.coreStep), closeUps: closeUps.filter { path.contains(.closeUp($0.key)) }, kinds: kinds)
    }

    /// Everybody at the same places, with the names in another size or with what came since. The last
    /// one asked for is the one that is shown.
    private func draw() {
        guard map != nil, let homes = picture?.map.homes else { return }
        let relations = source.relations, who = source.who, wide = self.wide, letters = MapLetters()
        drawing?.cancel()
        drawing = Task {
            let (made, picture) = await Task.detached(priority: .userInitiated) { () -> (MapCast, WholePicture) in
                let made = MapCast(CastMapLogic.cast(relations: relations, who: who))
                return (made, WholePicture(made, kept: homes, wide: wide, letters: letters))
            }.value
            guard !Task.isCancelled else { return }
            source.keep(picture.map.homes)
            chosen = choice(of: snapshot(), in: made.cast)
            map = made
            self.picture = picture
        }
    }

    /// From a group's page to its place on the whole map.
    private func show(group name: String) {
        guard let picture, let area = picture.map.areas.first(where: { picture.groups[$0.group].name == name }) else { return }
        camera.start = nil
        chosen = nil
        path = []
        Task {
            // Once the map is on the screen again.
            try? await Task.sleep(nanoseconds: 450_000_000)
            camera.fly(to: area.rect)
        }
    }
}

/// What every page of the map has: its colours, how far it goes, and Done at the same place.
private struct MapPage<Content: View>: View {
    @Environment(\.readerSurface) private var surface
    let title: String
    let upto: String?
    let done: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        content
            .themedBackground()
            .background { SheetHold().accessibilityHidden(true) }
            // The map is no list: without a colour of its own the navigation stack paints white.
            .background { (surface ?? Color(.systemGroupedBackground)).ignoresSafeArea() }
            .navigationTitle(title)
            .modifier(CastSubtitle(text: upto))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: done).accessibilityIdentifier("castmap.done") }
            }
    }
}

private struct CastSubtitle: ViewModifier {
    let text: String?
    func body(content: Content) -> some View {
        if #available(iOS 26, *), let text { content.navigationSubtitle(text) } else { content }
    }
}

// MARK: What the pages share

/// Cards, menus and ways on, the same on every page of the map.
@MainActor
struct MapHands {
    let source: CastMapSource
    let people: BookPeople
    let doors: PersonDoors
    @Binding var path: [MapStep]

    /// The server's list has nearly everybody; somebody only named in a tie still has a card.
    func card(of name: String, on map: MapCast) -> PersonCard {
        if let item = people.items.first(where: { TieLogic.key($0.name) == TieLogic.key(name) }) { return people.card(item) }
        return PersonCard(name: name, who: map.place(of: name).flatMap { map.cast.people[$0].description }, ties: [])
    }

    func ties(of name: String) -> [PersonTie] { TieLogic.ties(of: name, in: source.relations, upto: people.upto) }

    func open(_ step: MapStep) { if path.last != step { path.append(step) } }

    /// This is the map already; the other ways are as from any card.
    var cardDoors: PersonDoors { var doors = self.doors; doors.map = nil; return doors }

    /// Holding somebody. `closeUp`: whether they aren't in the middle of one already.
    func menu(_ name: String, on map: MapCast, closeUp: Bool = true) -> MapMenu {
        let card = self.card(of: name, on: map)
        var menu = MapMenu.ways(card, people: people, doors: doors) { open(.card(name)) }
        if closeUp { menu.items.insert(.init(title: "Show Only Their People", icon: "person.2.crop.square.stack") { open(.closeUp(name)) }, at: 0) }
        return menu
    }
}

extension MapMenu {
    /// `nowhere`: they were never named before this page.
    @MainActor static func ways(_ card: PersonCard, people: BookPeople, doors: PersonDoors, nowhere: @escaping () -> Void) -> MapMenu {
        var items = [Item(title: "Last Seen", icon: "book") {
            Task { if let place = await people.lastSeen(card) { doors.jump(place, nil) } else { nowhere() } }
        }]
        if let mentions = doors.mentions { items.append(Item(title: "Find Every Mention", icon: "text.magnifyingglass") { mentions(card) }) }
        if let ask = doors.ask { items.append(Item(title: "Ask About Them", icon: "text.bubble") { ask(PersonCardLogic.question(card)) }) }
        return MapMenu(items: items)
    }
}

/// The card of whoever is chosen: a few lines at the foot, all of it at the side of an iPad.
struct MapChosenCard: View {
    @Environment(\.readerCard) private var paper
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let card: PersonCard
    let hands: MapHands
    /// What they are to the one in the middle.
    var focus: PersonTie? = nil
    let beside: Bool
    /// The picture of only their people; nil: it is this one.
    let closeUp: (() -> Void)?
    /// Nobody chosen again; nil: there is always somebody.
    let close: (() -> Void)?
    @State private var pulled: CGFloat = 0

    static let width: CGFloat = 320
    static func goesBeside(_ width: CGFloat) -> Bool { PageShape.cardBeside(width: Double(width), card: Double(Self.width) + 12) }

    var body: some View {
        if beside {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if closeUp != nil { ways }
                    PersonCardView(card: card, people: hands.people, doors: hands.cardDoors, focus: focus, clear: close == nil ? 0 : 40)
                }
                .padding(18)
            }
            .scrollBounceBehavior(.basedOnSize)
            .overlay(alignment: .topTrailing) { closing }
            .frame(width: Self.width)
            .modifier(Plate(paper: paper))
        } else {
            VStack(alignment: .leading, spacing: 0) {
                // At the largest text sizes the lines would leave the map no room: they are one tap away.
                if !typeSize.isAccessibilitySize {
                    PersonCardView(card: card, people: hands.people, doors: hands.cardDoors, extent: .short, focus: focus, clear: close == nil ? 0 : 36)
                        .padding(.top, 14)
                } else {
                    Text(card.name).font(.headline).lineLimit(2).padding(.trailing, 36).padding(.top, 14).accessibilityAddTraits(.isHeader)
                    if let focus { Text(focus.words).font(.subheadline).lineLimit(2) }
                }
                ways.padding(.bottom, 4)
            }
            .padding(.horizontal, 16)
            .overlay(alignment: .topTrailing) { closing }
            .frame(maxWidth: 560)
            .modifier(Plate(paper: paper))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .offset(y: pulled)
            .mapDrag(moved: { if close != nil { pulled = max(0, $0) } }, ended: { way, more in
                if let close, way + more > 70, way > 12 {
                    close()
                } else {
                    withAnimation(reduceMotion ? nil : .snappy) { pulled = 0 }
                }
            })
            .accessibilityAction(.escape) { close?() }
        }
    }

    private struct Plate: ViewModifier {
        let paper: Color?
        func body(content: Content) -> some View {
            content
                .background(paper ?? Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 3)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("castmap.card")
        }
    }

    @ViewBuilder private var closing: some View {
        if let close { CardCloseButton(id: "castmap.card.close", action: close).padding(4) }
    }

    /// One under the other where the words are too long for a line.
    private var ways: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) { both }
            VStack(alignment: .leading, spacing: 0) { both }
        }
        .padding(.trailing, beside && close != nil ? 36 : 0)
    }

    @ViewBuilder private var both: some View {
        if let closeUp { way("Show Only Their People", "castmap.closeup", closeUp) }
        if !beside { way(closeUp == nil ? "More About \(PeopleGroups.callName(card.name))" : "More", "castmap.card.more") { hands.open(.card(card.name)) } }
    }

    private func way(_ title: String, _ id: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .accessibilityLabel(title == "More" ? "More About \(card.name)" : title)
        .accessibilityIdentifier(id)
    }
}

// MARK: Close up

/// One person and only their people, what they are to each other on the lines.
private struct CloseUpPage: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.readerSurface) private var surface
    @Environment(\.readerCard) private var paper

    let map: MapCast
    let name: String
    let hands: MapHands
    let wide: Bool
    /// Somebody around the middle.
    @Binding var chosen: String?
    @State private var rest: [MapSpoke] = []
    @State private var showRest = false
    /// Room for the card with what is between two people as well, so that choosing somebody moves nobody.
    @State private var foot: CGFloat = 0

    var body: some View {
        GeometryReader { space in
            let beside = MapChosenCard.goesBeside(space.size.width)
            if let at = map.place(of: name) {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        OnePersonMap(map: map, relations: hands.source.relations, centre: at, here: hands.people.here, upto: hands.people.upto, wide: wide, tied: chosen,
                                     choose: { choose($0) }, more: { rest = $0; showRest = true }, menu: { hands.menu($0, on: map, closeUp: $0 != map.cast.people[at].name) })
                        if !beside {
                            card(map.cast.people[at].name, beside: false)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if foot == 0 { foot = $0 + 18 } }
                                .frame(maxWidth: .infinity, minHeight: foot, alignment: .bottom)
                        }
                    }
                    if beside { card(map.cast.people[at].name, beside: true).padding([.vertical, .trailing], 12) }
                }
            } else {
                ContentUnavailableView("Not on the Map", systemImage: "point.3.connected.trianglepath.dotted", description: Text("Nobody met so far is anything to them."))
            }
        }
        .sheet(isPresented: $showRest) { restList.mapSheet(surface, paper, scheme) }
    }

    private func choose(_ name: String?) {
        withAnimation(reduceMotion ? nil : .snappy) { chosen = name }
        if let name { UIAccessibility.post(notification: .announcement, argument: "\(name) chosen") }
    }

    /// Somebody chosen, or else the one in the middle.
    private func card(_ middle: String, beside: Bool) -> some View {
        let shown = chosen ?? middle
        return MapChosenCard(card: hands.card(of: shown, on: map), hands: hands, focus: chosen == nil ? nil : hands.ties(of: shown).first { $0.other == middle }, beside: beside,
                             closeUp: chosen == nil ? nil : { hands.open(.closeUp(shown)) }, close: chosen == nil ? nil : { choose(nil) })
            .id(shown)
            .transition(.opacity)
    }

    /// Who there was no room for around the middle.
    private var restList: some View {
        NavigationStack {
            List {
                Group {
                    ForEach(rest) { spoke in
                        Button { showRest = false; choose(spoke.name) } label: {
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
            .navigationTitle("Also Tied to \(PeopleGroups.callName(name))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showRest = false }.accessibilityIdentifier("castmap.rest.done") } }
        }
        .toolSheet()
    }
}

/// All of somebody's card.
private struct MapCardPage: View {
    let name: String
    let map: MapCast
    let hands: MapHands

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                PersonCardView(card: hands.card(of: name, on: map), people: hands.people, doors: hands.cardDoors, showsName: false)
                // From a close-up of them there is nothing new behind it.
                if !hands.path.contains(.closeUp(name)), map.place(of: name) != nil {
                    Button("Show Only Their People") { hands.open(.closeUp(name)) }.glassButton().frame(minHeight: 44).accessibilityIdentifier("castmap.card.closeup")
                }
            }
            .padding(20)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("castmap.fullcard")
    }
}
