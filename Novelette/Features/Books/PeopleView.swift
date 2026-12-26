import SwiftUI

// People: everyone met so far, the ones on this page first. The Cast Map stands over them in small, a
// row opens the person's card, places and things have their own side, and in a new volume the people of the
// books before are there from the first page. Which part somebody is in is decided in
// Core/PeopleList.swift.

struct PeopleView: View {
    @Environment(\.dismiss) private var dismiss
    let ai: BookAISession
    let people: BookPeople
    let doors: PersonDoors
    /// Whether the map is offered at all.
    let mapped: Bool
    @State private var query = ""
    @State private var things = false
    @State private var castMap: CastMapSource?
    @State private var showCastMap = false
    @State private var sketch: MapSketch?
    /// Whether there was a map when the names first showed. One found later is offered under them, so
    /// that nothing moves under a finger.
    @State private var mapFirst: Bool?

    @State private var searchOpen = false

    private var hasMap: Bool { mapped && ai.mapped }
    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let places = people.items.filter { !PeopleListLogic.isPerson($0) }
        let found = searching ? PeopleListLogic.search(query, in: people.known) : []
        NavigationStack {
            List {
                Group {
                    if searching {
                        Section { ForEach(found, id: \.name) { row($0) } }
                    } else {
                        if hasMap, mapFirst ?? true, !people.known.isEmpty { Section { mapCard } }
                        if !places.isEmpty { Section { side }.listSectionSpacing(.compact) }
                        if things, !places.isEmpty {
                            Section { ForEach(places, id: \.name) { row($0) } } footer: { footnote }
                        } else {
                            sections
                        }
                        if hasMap, mapFirst == false { Section { mapCard } }
                    }
                }
                .readerCards()
            }
            // The switch sits right under the search field, without the room a first card gets.
            .contentMargins(.top, places.isEmpty || searching ? nil : 8, for: .scrollContent)
            .accessibilityIdentifier("who.list")
            .readerSurfaceInside()
            .overlay { if searching, found.isEmpty { ContentUnavailableView.search(text: query) } else if people.known.isEmpty { waiting } }
            .searchable(text: $query, isPresented: $searchOpen, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Names")
            .sheetSearchedByKey($searchOpen)
            .navigationTitle("People")
            .modifier(Subtitle(text: ai.who.flatMap { people.label($0.upto) }.map { "Up to \($0)" }))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("who.done")
                }
            }
            .task(id: people.known.count) { await people.look() }
            .task(id: ai.who?.upto) {
                guard mapped else { return }
                if mapFirst == nil, ai.who != nil { mapFirst = ai.mapped }
                castMap = await ai.mapSource(label: people.label)
            }
            .task(id: "\(castMap?.relations.upto ?? -1) \(people.looks > 0)") { await draw() }
            .castMap(isPresented: $showCastMap, source: castMap, people: people, doors: leaving, onLeave: doors.onMapLeave)
        }
        .toolSheet()
    }

    // MARK: Parts

    private var mapCard: some View {
        Button { openMap() } label: { CastMapRow(sketch: sketch) }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Cast Map")
            .accessibilityValue("Everyone met so far, and what they are to each other")
            .accessibilityIdentifier("people.map")
    }

    private func draw() async {
        guard let castMap, people.looks > 0 else { return }
        let relations = castMap.relations, who = castMap.who, here = people.here, upto = people.upto
        let made = await Task.detached(priority: .userInitiated) { () -> MapSketch? in
            let map = MapCast(CastMapLogic.cast(relations: relations, who: who))
            return MapSketch.make(map.cast, groups: map.groupOf, relations: relations, here: here, upto: upto)
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.2)) { sketch = made }
    }

    private func openMap(on name: String? = nil) {
        Task {
            // Tapped before the ties are here.
            if castMap == nil { castMap = await ai.mapSource(label: people.label) }
            guard castMap != nil else { return }
            castMap?.start = name
            showCastMap = true
        }
    }

    private var side: some View {
        Picker("Shows", selection: $things) {
            Text("People").tag(false)
            Text("Places and Things").tag(true)
        }
        .pickerStyle(.segmented)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
        .accessibilityIdentifier("people.side")
    }

    @ViewBuilder private var sections: some View {
        let parts = PeopleListLogic.sections(people.items, earlier: people.earlier, here: people.here)
        ForEach(parts) { part in
            Section {
                ForEach(part.people, id: \.name) { row($0) }
            } header: {
                Text(title(part.part)).textCase(nil).accessibilityIdentifier("people.part.\(part.part.rawValue)")
            } footer: {
                if part.id == parts.last?.id { footnote }
            }
        }
        if people.items.isEmpty, !parts.isEmpty {
            // Only the books before have anybody yet: said once, under them.
            Text(ai.whoState.reason(.names)).font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear).accessibilityIdentifier("ai.waiting")
        }
    }

    /// One volume before this one has a name; several are "earlier books".
    private func title(_ part: PeopleListLogic.Part) -> String {
        let books = Set(people.earlier.map(\.book))
        return part == .earlier && books.count == 1 ? "From \(books.first ?? "")" : part.title
    }

    private var footnote: some View {
        Text("Only from what you've read. \(RecapLogic.attribution(ai.who?.model)); it can make mistakes.")
    }

    /// Nobody yet: why, instead of an empty list.
    @ViewBuilder private var waiting: some View {
        if ai.whoState == .loading {
            ProgressView().accessibilityIdentifier("ai.waiting")
        } else {
            ContentUnavailableView {
                Label("Nobody Yet", systemImage: ai.whoState == .offline ? "wifi.exclamationmark" : "person.2")
            } description: {
                Text(ai.whoState.reason(.names)).accessibilityIdentifier("ai.waiting")
            } actions: {
                if ai.whoState == .offline || ai.whoState == .failed {
                    Button("Try Again") { ai.retryIfFailed() }.glassButton().accessibilityIdentifier("ai.retry")
                }
            }
        }
    }

    private func row(_ item: PublicationWho.Item) -> some View {
        NavigationLink { PersonPage(name: item.name, people: people, doors: opening) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.headline)
                if let description = item.description, !description.isEmpty { Text(description).font(.subheadline) }
                if let line = RecapLogic.appearanceLine(item, label: people.label) {
                    Text(line).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        }
        .contextMenu { MapMenuItems(menu: menu(item)) }
        .accessibilityIdentifier("who.item.\(item.name)")
    }

    /// Holding a row: the same as holding somebody on the map.
    private func menu(_ item: PublicationWho.Item) -> MapMenu {
        let card = people.card(item)
        var menu = MapMenu.ways(card, people: people, doors: doors) { doors.jump(nil, item.firstAppearance?.position) }
        if castMap != nil, TieLogic.hasTies(item.name, in: ai.relations) {
            menu.items.insert(.init(title: "See on Map", icon: "point.3.connected.trianglepath.dotted") { openMap(on: item.name) }, at: 0)
        }
        return menu
    }

    // MARK: Ways out

    /// The map comes up over this list, so the list is there again after it.
    private var opening: PersonDoors {
        var doors = self.doors
        doors.map = castMap == nil ? nil : { name in openMap(on: name) }
        return doors
    }

    /// From the map over this list: that goes first, then the list with whatever it leads to.
    private var leaving: PersonDoors {
        func after(_ work: @escaping @MainActor () -> Void) {
            showCastMap = false
            Task { @MainActor in try? await Task.sleep(nanoseconds: 500_000_000); work() }
        }
        let doors = self.doors
        var out = doors
        out.jump = { place, position in after { doors.jump(place, position) } }
        out.mentions = doors.mentions.map { go in { card in after { go(card) } } }
        out.ask = doors.ask.map { go in { question in after { go(question) } } }
        return out
    }

    /// The system subtitle under the title on iOS 26; nothing before it.
    private struct Subtitle: ViewModifier {
        let text: String?
        func body(content: Content) -> some View {
            if #available(iOS 26, *), let text { content.navigationSubtitle(text) } else { content }
        }
    }
}

/// The Cast Map in small: somebody of this page and the ones nearest to them. As high before it is drawn.
private struct CastMapRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let sketch: MapSketch?

    var body: some View {
        let way = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 14))
        way {
            ZStack { if let sketch { MapSketchView(sketch: sketch).transition(.opacity) } }.frame(width: 124, height: 84)
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cast Map").font(.headline)
                    Text("Who is what to whom, so far").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(Color.primary)
        .contentShape(Rectangle())
    }
}

/// A few people and their lines, in the map's colours, without a word.
private struct MapSketchView: View {
    @Environment(\.readerCard) private var paper
    let sketch: MapSketch

    var body: some View {
        Canvas { context, size in
            func at(_ dot: MapSketch.Dot) -> CGPoint { CGPoint(x: 8 + dot.x * (size.width - 16), y: 8 + dot.y * (size.height - 16)) }
            for line in sketch.lines {
                var path = Path()
                path.move(to: at(sketch.dots[line.from]))
                path.addLine(to: at(sketch.dots[line.to]))
                let own = line.from == 0
                context.stroke(path, with: .color(line.kind.color.opacity(own ? 0.75 : 0.3)), style: CastDrawingStyle.stroke(line.kind, width: own ? 1.6 : 1))
            }
            for (i, dot) in sketch.dots.enumerated() {
                let p = at(dot), r: CGFloat = i == 0 ? 8.5 : 5.5
                let box = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
                context.fill(Path(ellipseIn: box.insetBy(dx: -1.5, dy: -1.5)), with: .color(paper ?? Color(.secondarySystemGroupedBackground)))
                context.fill(Path(ellipseIn: box), with: .color(i == 0 ? .accentColor : dot.group.map(CastDrawingStyle.shade) ?? .gray))
            }
        }
        .accessibilityHidden(true)
    }
}
