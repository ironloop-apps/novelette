import SwiftUI
import UIKit

// The Cast Map's second side: everybody. Up to 25 people in one picture with their groups named;
// more than that would be a tangle, so the groups stand for their people and a tap opens one. A
// search finds anybody, and the same is there as a list. Choosing somebody puts them in the middle
// of the first side.

struct EveryoneView<Card: View>: View {
    @Environment(\.readerCard) private var paper
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    let map: MapCast
    let source: CastMapSource
    let here: PeopleHere
    let wide: Bool
    let asList: Bool
    /// The few lines about somebody picked in the picture.
    let card: (String) -> Card
    let choose: (String) -> Void

    @State private var query = ""
    /// The group opened, of a cast too large for one picture.
    @State private var opened: String?
    /// Kinds of tie picked; none picked shows them all.
    @State private var kinds: Set<RelationKind> = []
    @State private var selected: String?
    @State private var cardHeight: CGFloat = 0

    private var cast: Cast { map.cast }
    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    private var large: Bool { cast.people.count > EveryoneLogic.mostInOnePicture }

    var body: some View {
        VStack(spacing: 0) {
            search
            if searching {
                results
            } else if asList {
                list
            } else if !large {
                picture(cast, groups: map.groups, colours: Array(map.groups.indices), named: true)
            } else if let opened, let bubble = bubbles.first(where: { $0.title == opened }) {
                group(bubble)
            } else {
                bubbleField
            }
            if !searching, asList || !large || opened != nil { legend }
        }
    }

    // MARK: Search

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search \(cast.people.count) people", text: $query)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("castmap.search")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -12)
                .padding(.trailing, -12)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .frame(maxWidth: 560)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var results: some View {
        let found = EveryoneLogic.search(query, cast, who: source.who)
        return List {
            Group {
                ForEach(found, id: \.self) { i in row(i) }
            }
            .readerCards()
        }
        .readerSurfaceInside()
        .scrollDismissesKeyboard(.immediately)
        .overlay { if found.isEmpty { ContentUnavailableView.search(text: query) } }
        .accessibilityIdentifier("castmap.results")
    }

    // MARK: List

    private var near: Set<Int> { EveryoneLogic.inThisChapter(cast, here: here) }

    private var list: some View {
        let tied = Set(cast.ties.filter { CastMapLogic.drawn($0, picked: kinds) != nil }.flatMap { [$0.a, $0.b] })
        let sections = EveryoneLogic.sections(cast, groups: map.groups, here: here).compactMap { section -> PeopleSection? in
            let people = kinds.isEmpty ? section.people : section.people.filter(tied.contains)
            return people.isEmpty ? nil : PeopleSection(title: section.title, people: people)
        }
        return List {
            Group {
                ForEach(sections) { section in
                    Section {
                        ForEach(section.people, id: \.self) { i in row(i) }
                    } header: {
                        Text(section.title).textCase(nil)
                    }
                }
            }
            .readerCards()
        }
        .readerSurfaceInside()
        .accessibilityIdentifier("castmap.list")
    }

    private func row(_ i: Int) -> some View {
        let person = cast.people[i]
        return Button { choose(person.name) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(person.name).font(.headline).foregroundStyle(Color.primary)
                    if let description = person.description, !description.isEmpty {
                        Text(description).font(.subheadline).foregroundStyle(Color.primary)
                    }
                    Text(CastMapLogic.summary(of: i, in: cast)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Puts them in the middle")
        .accessibilityIdentifier("castmap.row.\(person.name)")
    }

    // MARK: Groups of a large cast

    private var bubbles: [PeopleSection] { EveryoneLogic.bubbles(cast, groups: map.groups, here: here) }

    private var bubbleField: some View {
        let near = self.near
        let least: CGFloat = typeSize.isAccessibilitySize ? 300 : wide ? 210 : 158
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: least), spacing: 12)], spacing: 12) {
                ForEach(bubbles) { bubble in self.bubble(bubble, near: bubble.people.filter(near.contains).count) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .accessibilityIdentifier("castmap.bubbles")
    }

    private func bubble(_ group: PeopleSection, near: Int) -> some View {
        let colour = map.groups.firstIndex { $0.name == group.title }.map(CastDrawingStyle.shade)
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let names = group.people.prefix(3).map { PeopleGroups.callName(cast.people[$0].name) }.joined(separator: ", ")
        return Button { withAnimation(reduceMotion ? nil : .snappy) { opened = group.title } } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(group.title).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                Text(names).font(.subheadline).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    if near > 0 { Circle().fill(Color.accentColor).frame(width: 8, height: 8) }
                    Text(near > 0 ? "\(group.people.count) people, \(near) in this chapter" : "\(group.people.count) people").font(.caption).lineLimit(2)
                }
            }
            .foregroundStyle(Color.primary)
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background((colour ?? Color.secondary).opacity(near > 0 ? 0.32 : 0.17), in: shape)
            .background(paper ?? Color(.secondarySystemGroupedBackground), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows them")
        .accessibilityIdentifier("castmap.group.\(group.title)")
    }

    /// One group by itself: a picture where its people are tied to each other, else a list.
    @ViewBuilder private func group(_ group: PeopleSection) -> some View {
        let small = EveryoneLogic.only(group.people, of: cast)
        HStack {
            Button { withAnimation(reduceMotion ? nil : .snappy) { opened = nil; selected = nil } } label: {
                Label("All Groups", systemImage: "chevron.left").font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("castmap.groups.back")
            Spacer()
            Text(group.title).font(.subheadline.weight(.semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
        }
        .padding(.horizontal, 16)
        if small.ties.isEmpty || small.people.count > EveryoneLogic.mostInOnePicture {
            List {
                Group { ForEach(group.people, id: \.self) { i in row(i) } }.readerCards()
            }
            .readerSurfaceInside()
        } else {
            picture(small, groups: [PeopleGroup(name: group.title, members: Array(small.people.indices))],
                    colours: [map.groups.firstIndex { $0.name == group.title } ?? 0], named: false)
                .id(group.title)
        }
    }

    // MARK: The picture

    /// `colours`: each group's place among all of them, so its colour is the same everywhere.
    private func picture(_ cast: Cast, groups: [PeopleGroup], colours: [Int], named: Bool) -> some View {
        EveryonePicture(cast: cast, groups: groups, colours: colours, named: named, relations: source.relations, who: source.who, wide: wide,
                        picked: kinds, covered: selected == nil ? 0 : cardHeight, selected: $selected)
            .overlay(alignment: .bottom) {
                if let selected {
                    card(selected)
                        .overlay(alignment: .topTrailing) {
                            CardCloseButton(id: "castmap.card.close") { withAnimation(reduceMotion ? nil : .snappy) { self.selected = nil } }.padding(.trailing, 14)
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
    }

    // MARK: Kinds of tie

    /// What the lines mean, and a filter: picking kinds shows only those.
    private var legend: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(CastMapLogic.legend(cast), id: \.self) { kind in chip(kind) }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .padding(.vertical, 4)
        .readerFieldBar()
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

/// People on a map that can be moved and zoomed, laid out off the main thread.
struct EveryonePicture: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.readerSurface) private var surface
    @Environment(\.readerCard) private var card

    let cast: Cast
    let groups: [PeopleGroup]
    let colours: [Int]
    let named: Bool
    let relations: PublicationRelations
    let who: PublicationWho?
    let wide: Bool
    let picked: Set<RelationKind>
    /// What the card hides at the foot.
    let covered: CGFloat
    @Binding var selected: String?

    @State private var drawing: CastDrawing?
    @State private var camera = CastCamera()

    var body: some View {
        ZStack {
            if let drawing {
                CastCanvas(drawing: drawing, camera: camera, picked: picked, selected: selected, card: card, surface: surface ?? Color(.systemGroupedBackground))
                    .transition(.opacity)
                CastScroll(drawing: drawing, camera: camera, bottom: max(covered, 1), still: reduceMotion) { person in
                    withAnimation(reduceMotion ? nil : .snappy) { selected = person }
                }
                .accessibilityHidden(true)
                people(drawing)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .overlay(alignment: .bottomTrailing) { if selected == nil { fit } }
        .background { keys }
        .task { await draw() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("castmap.everyone")
    }

    private func draw() async {
        guard drawing == nil else { return }
        let cast = self.cast, groups = self.groups, colours = self.colours, named = self.named, relations = self.relations, who = self.who, wide = self.wide
        let made = await Task.detached(priority: .userInitiated) { () -> CastDrawing in
            let names = cast.people.map { CastMapLogic.nameLines($0.name) }
            // The whole cast grows with the story, so reading on adds to the same picture.
            let story = named ? CastMapLogic.story(relations: relations, who: who) : []
            let placement = CastMapLayout.place(cast, sizes: names.map(CastDrawingStyle.size), aspect: CastMapLayout.aspect(wide: wide), story: story,
                                                groups: groups.map(\.members))
            let group = PeopleGroups.index(groups, count: cast.people.count).map { $0.map { colours[$0] } }
            var drawing = CastDrawing(cast: cast, names: names, placement: placement, group: group)
            if named {
                let spots = EveryoneLogic.labels(groups.map { (members: $0.members, name: CastDrawingStyle.labelSize($0.name)) }, names: placement.names)
                for (i, spot) in spots.enumerated() { if let spot { drawing.labels.append((name: groups[i].name, group: colours[i], rect: spot)) } }
            }
            return drawing
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(.easeInOut(duration: 0.25)) { drawing = made }
    }

    /// The names for Voice Control, Switch Control and VoiceOver; touches go to the map below.
    private func people(_ drawing: CastDrawing) -> some View {
        GeometryReader { space in
            let screen = CGRect(origin: .zero, size: space.size)
            ForEach(Array(drawing.cast.people.enumerated()), id: \.element.id) { i, person in
                let frame = camera.onScreen(drawing.placement.names[i])
                if camera.scale > 0, screen.intersects(frame) {
                    Color.clear
                        .frame(width: frame.width, height: frame.height)
                        .accessibilityElement()
                        .accessibilityLabel(person.name)
                        .accessibilityValue(CastMapLogic.summary(of: i, in: drawing.cast))
                        .accessibilityAddTraits(person.name == selected ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { selected = person.name }
                        .accessibilityIdentifier("castmap.name.\(person.name)")
                        .position(x: frame.midX, y: frame.midY)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var fit: some View {
        Button { camera.fit() } label: {
            Label("Fit to Screen", systemImage: "arrow.up.left.and.down.right.magnifyingglass")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .glassButton()
        .keyboardShortcut("0", modifiers: .command)
        .padding(12)
        .accessibilityIdentifier("castmap.fit")
    }

    /// Zoom from a keyboard.
    private var keys: some View {
        Group {
            Button("Zoom In") { camera.zoom(by: 1.4) }.keyboardShortcut("+", modifiers: .command)
            Button("Zoom In") { camera.zoom(by: 1.4) }.keyboardShortcut("=", modifiers: .command)
            Button("Zoom Out") { camera.zoom(by: 1 / 1.4) }.keyboardShortcut("-", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}
