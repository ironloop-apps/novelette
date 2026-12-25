import SwiftUI
import UIKit

// One person in the middle of the Cast Map, the people around them, and what they are to each
// other written on the lines. It always fits the screen: who has no room waits under "+5 more".
// Where everything goes is decided in Core/PeopleMap.swift.

struct OnePersonMap: View {
    @Environment(\.readerSurface) private var surface
    @Environment(\.readerCard) private var card
    @Environment(\.dynamicTypeSize) private var typeSize

    let map: MapCast
    let relations: PublicationRelations
    let centre: Int
    let here: PeopleHere
    let upto: Int
    let wide: Bool
    /// Whose line is picked.
    let tied: String?
    let move: (String) -> Void
    /// The one in the middle was tapped.
    let open: () -> Void
    let tie: (String?) -> Void
    let more: ([MapSpoke]) -> Void
    let menu: (String) -> MapMenu
    @State private var kept = Kept()

    var body: some View {
        GeometryReader { space in
            let scene = kept.scene(Key(centre: centre, size: space.size, here: here, wide: wide, type: typeSize)) { MapScene.make(self, in: space.size) }
            ZStack {
                if let scene {
                    lines(scene)
                    words(scene)
                    names(scene)
                } else {
                    Text("There is no room for the map here. Everyone lists the same people.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                        .position(x: space.size.width / 2, y: space.size.height / 2)
                }
            }
            .frame(width: space.size.width, height: space.size.height)
            .contentShape(Rectangle())
            .onTapGesture { spot in tie(scene?.spoke(near: spot)) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("castmap.map")
    }

    // MARK: Lines

    @ViewBuilder private func lines(_ scene: MapScene) -> some View {
        // Among the people around: thin, and only where there is room for them.
        ForEach(scene.across) { line in
            line.shape.stroke(Color.secondary.opacity(0.35), lineWidth: 0.8).transition(.opacity)
        }
        ForEach(scene.spokes) { line in
            let picked = line.other == tied
            line.shape.stroke(line.kind.color.opacity(picked || tied == nil ? 0.9 : 0.4), style: CastDrawingStyle.stroke(line.kind, width: picked ? 3 : 1.8))
                .transition(.opacity)
        }
    }

    /// In the text's own colour with a dot of the line's: coloured words are hard to read on sepia.
    @ViewBuilder private func words(_ scene: MapScene) -> some View {
        ForEach(scene.words) { word in
            Button { tie(word.id == tied ? nil : word.id) } label: {
                HStack(spacing: 4) {
                    Circle().fill(word.kind.color).frame(width: 6, height: 6)
                    Text(word.text).font(.system(size: scene.type.word, weight: .medium)).foregroundStyle(Color.primary).fixedSize()
                }
                .frame(width: word.rect.width, height: word.rect.height)
                .background(ground, in: Capsule())
                .overlay { if word.id == tied { Capsule().strokeBorder(Color.accentColor, lineWidth: 1.5) } }
                .frame(width: word.rect.width, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .position(x: word.rect.midX, y: word.rect.midY)
            .transition(.opacity)
            // Said with the name it leads to.
            .accessibilityHidden(true)
            .accessibilityIdentifier("castmap.word.\(word.id)")
        }
        ForEach(scene.groups) { group in
            Text(group.text)
                .font(.system(size: scene.type.word, weight: .semibold))
                .foregroundStyle(.secondary)
                .fixedSize()
                .position(x: group.rect.midX, y: group.rect.midY)
                .allowsHitTesting(false)
                .transition(.opacity)
                .accessibilityHidden(true)
        }
    }

    private var ground: Color { surface ?? Color(.systemGroupedBackground) }
    private var paper: Color { card ?? Color(.secondarySystemGroupedBackground) }

    // MARK: Names

    /// The one in the middle is in the same list as the others, so a tapped name glides there.
    @ViewBuilder private func names(_ scene: MapScene) -> some View {
        ForEach(scene.names) { name in
            let hold = menu(name.id)
            Button { if name.middle { open() } else { move(name.id) } } label: { chip(name, scene.type) }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(action: hold.lastSeen) { Label("Last Seen", systemImage: "book") }
                    if let mentions = hold.mentions { Button(action: mentions) { Label("Find Every Mention", systemImage: "text.magnifyingglass") } }
                    if let ask = hold.ask { Button(action: ask) { Label("Ask About Them", systemImage: "text.bubble") } }
                }
                .position(x: name.rect.midX, y: name.rect.midY)
                .transition(.opacity)
                .accessibilityLabel(name.id)
                .accessibilityValue(name.said)
                .accessibilityHint(name.middle ? "Opens who they are" : "Puts them in the middle")
                .accessibilitySortPriority(name.middle ? 1 : 0)
                .accessibilityIdentifier(name.middle ? "castmap.centre.\(name.id)" : "castmap.person.\(name.id)")
        }
        if let rest = scene.more {
            Button { more(scene.rest) } label: {
                Text(rest.text)
                    .font(.system(size: scene.type.name, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .fixedSize()
                    .frame(width: rest.rect.width, height: rest.rect.height)
                    .background(Color.accentColor.opacity(0.13), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .position(x: rest.rect.midX, y: rest.rect.midY)
            .transition(.opacity)
            .accessibilityIdentifier("castmap.more")
        }
    }

    private func chip(_ name: MapScene.Name, _ type: MapType) -> some View {
        let shape = RoundedRectangle(cornerRadius: name.isGroup ? 7 : 14, style: .continuous)
        let tint: Color = name.middle ? Color.accentColor.opacity(0.22) : name.group.map { CastDrawingStyle.shade($0).opacity(name.near ? 0.36 : 0.18) } ?? .clear
        return VStack(spacing: 0) {
            ForEach(Array(name.lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.system(size: name.middle ? type.middle : type.name, weight: .semibold)).fixedSize()
            }
        }
        // Paler when they aren't in this chapter, and still easy to read.
        .foregroundStyle(Color.primary.opacity(name.middle || name.near ? 1 : 0.72))
        .frame(width: name.rect.width, height: name.rect.height)
        .background(tint, in: shape)
        .background(paper, in: shape)
        .overlay(shape.strokeBorder(name.middle ? Color.accentColor : Color.secondary.opacity(name.near ? 0.55 : 0.28), lineWidth: name.middle ? 2 : 1))
        .overlay(alignment: .topTrailing) {
            if name.dot { Circle().fill(Color.accentColor).frame(width: 9, height: 9).overlay(Circle().strokeBorder(ground, lineWidth: 1.5)).offset(x: 2, y: -2) }
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }

    // MARK: Kept

    struct Key: Equatable {
        var centre: Int
        var size: CGSize
        var here: PeopleHere
        var wide: Bool
        var type: DynamicTypeSize
    }

    /// The last picture made. Laying it out is quick, but not for every frame of a rotation.
    @MainActor
    final class Kept {
        private var key: Key?
        private var made: MapScene?

        func scene(_ key: Key, _ make: () -> MapScene?) -> MapScene? {
            if self.key != key { made = make(); self.key = key }
            return made
        }
    }
}

/// The sizes the map is written in: the reader's own text size, up to where names would no longer
/// fit side by side.
struct MapType: Equatable {
    var name: CGFloat
    var middle: CGFloat
    var word: CGFloat

    init(wide: Bool) {
        let scale = min(max(UIFontMetrics.default.scaledValue(for: 100) / 100, 0.85), 2)
        name = (wide ? 15 : 13) * scale
        middle = (wide ? 18 : 15) * scale
        word = (wide ? 13 : 11.5) * scale
    }

    static func size(_ lines: [String], _ font: CGFloat, _ weight: UIFont.Weight) -> CGSize {
        let font = UIFont.systemFont(ofSize: font, weight: weight)
        let sizes = lines.map { ($0 as NSString).size(withAttributes: [.font: font]) }
        return CGSize(width: (sizes.map(\.width).max() ?? 0).rounded(.up), height: sizes.reduce(0) { $0 + $1.height }.rounded(.up))
    }

    func chip(_ lines: [String], middle: Bool = false) -> MapShape.Size {
        let size = Self.size(lines, middle ? self.middle : name, .semibold)
        return MapShape.Size(width: Double(max(size.width + 22, 40)), height: Double(max(size.height + 14, 36)))
    }

    /// Words on a line, with their dot.
    func words(_ text: String) -> MapShape.Size {
        let size = Self.size([text], word, .medium)
        return MapShape.Size(width: Double(size.width + 24), height: Double(size.height + 4))
    }

    func label(_ text: String) -> MapShape.Size {
        let size = Self.size([text], word, .semibold)
        return MapShape.Size(width: Double(size.width), height: Double(size.height))
    }
}

/// A straight line that follows its two ends as they move.
struct MapLine: Shape {
    var from: CGPoint
    var to: CGPoint

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(from.x, from.y), AnimatablePair(to.x, to.y)) }
        set {
            from = CGPoint(x: newValue.first.first, y: newValue.first.second)
            to = CGPoint(x: newValue.second.first, y: newValue.second.second)
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        return path
    }
}

/// Everything on the map of one person, in points of the screen.
struct MapScene {
    struct Name: Identifiable {
        var id: String
        var lines: [String]
        var rect: CGRect
        var middle = false
        var isGroup = false
        /// In this chapter, or nobody knows who is.
        var near = true
        /// Marked as in this chapter.
        var dot = false
        var group: Int?
        /// For VoiceOver: what they are to the one in the middle.
        var said = ""
    }
    struct Line: Identifiable {
        var id: String
        var other: String
        var kind: RelationKind
        var shape: MapLine
    }
    struct Word: Identifiable {
        var id: String
        var text: String
        var kind = RelationKind.other
        var rect: CGRect
    }

    var type: MapType
    var names: [Name] = []
    var spokes: [Line] = []
    var across: [Line] = []
    var words: [Word] = []
    var groups: [Word] = []
    var more: Word?
    var rest: [MapSpoke] = []

    @MainActor
    static func make(_ view: OnePersonMap, in size: CGSize) -> MapScene? {
        let cast = view.map.cast, type = MapType(wide: view.wide)
        guard size.width > 60, size.height > 60, cast.people.indices.contains(view.centre) else { return nil }
        let ranked = PersonMapLogic.ranked(view.centre, cast: cast, relations: view.relations, here: view.here, groups: view.map.groupOf, upto: view.upto)
        let area = MapShape.Size(width: Double(size.width), height: Double(size.height))
        let middle = CastMapLogic.nameLines(cast.people[view.centre].name)
        // Measured once: the ring is tried with fewer and fewer people until it fits.
        let chips = Dictionary(ranked.map { ($0.name, type.chip(CastMapLogic.nameLines($0.name))) }, uniquingKeysWith: { a, _ in a })
        let offered = Dictionary(ranked.map { ($0.name, wordsOffered($0.tie)) }, uniquingKeysWith: { a, _ in a })
        let written = offered.mapValues { $0.map(type.words) }
        let room = RingLayout.fitting(most: PersonMapLogic.limit(wide: view.wide), least: 0) { count -> (Made, cost: Int)? in
            let ring = PersonMapLogic.ring(ranked, centre: view.centre, count: count)
            let shown = PersonMapLogic.groupsAround(ring, groups: view.map.groupOf)
            let found = RingLayout.place(centre: type.chip(middle, middle: true), nodes: ring.around.map { chips[$0.name] ?? type.chip([$0.name]) },
                                         more: ring.more.isEmpty ? nil : type.chip(["+\(ring.more.count) more"]), words: ring.around.map { written[$0.name] ?? [] },
                                         groups: shown.map { (places: $0.places, name: type.label(view.map.groups[$0.group].name)) }, in: area)
            return found.map { (Made(ring: ring, shown: shown, place: $0.placement), $0.cost) }
        }
        guard let made = room?.made else { return nil }

        var scene = MapScene(type: type)
        let known = !view.here.chapter.isEmpty
        let own = cast.people[view.centre]
        let named = Set(made.shown.map(\.group))
        scene.names.append(Name(id: own.name, lines: middle, rect: made.place.centre.cgRect, middle: true, isGroup: own.isGroup, said: CastMapLogic.summary(of: view.centre, in: cast)))
        for (i, spoke) in made.ring.around.enumerated() {
            let rect = made.place.nodes[i]
            scene.names.append(Name(id: spoke.name, lines: CastMapLogic.nameLines(spoke.name), rect: rect.cgRect, isGroup: cast.people[spoke.person].isGroup,
                                    near: spoke.here || !known, dot: spoke.here, group: spoke.group.flatMap { named.contains($0) ? $0 : nil },
                                    said: spoke.tie.words + (spoke.here ? ", in this chapter" : "")))
            scene.spokes.append(line(own.name, spoke.name, spoke.name, spoke.tie.kind, made.place.centre, rect))
            if let word = made.place.words[i], let text = offered[spoke.name]?[word.choice] {
                scene.words.append(Word(id: spoke.name, text: text, kind: spoke.tie.kind, rect: word.rect.cgRect))
            }
        }
        if view.wide {
            for (a, b) in PersonMapLogic.across(made.ring, cast: cast) {
                scene.across.append(line(made.ring.around[a].name, made.ring.around[b].name, "", .other, made.place.nodes[a], made.place.nodes[b]))
            }
        }
        for (group, rect) in zip(made.shown, made.place.groups) {
            if let rect { scene.groups.append(Word(id: view.map.groups[group.group].name, text: view.map.groups[group.group].name, rect: rect.cgRect)) }
        }
        if let rect = made.place.more { scene.more = Word(id: "more", text: "+\(made.ring.more.count) more", rect: rect.cgRect) }
        scene.rest = made.ring.more
        return scene
    }

    private struct Made {
        var ring: PersonMap
        var shown: [(group: Int, places: [Int])]
        var place: RingLayout.Placement
    }

    /// Their own words where those are short, else the kind of tie.
    private static func wordsOffered(_ tie: PersonTie) -> [String] {
        let own = tie.short, kind = tie.kind == .other ? "" : tie.kind.shortLabel
        return own == kind ? [own].filter { !$0.isEmpty } : [own, kind].filter { !$0.isEmpty }
    }

    /// Between two people whichever of them is in the middle, so it turns with them.
    private static func line(_ a: String, _ b: String, _ other: String, _ kind: RelationKind, _ from: MapShape.Rect, _ to: MapShape.Rect) -> Line {
        let ends = RingLayout.visible(from, to)
        let p = CGPoint(x: ends.from.x, y: ends.from.y), q = CGPoint(x: ends.to.x, y: ends.to.y)
        return a < b ? Line(id: "\(a)|\(b)", other: other, kind: kind, shape: MapLine(from: p, to: q))
            : Line(id: "\(b)|\(a)", other: other, kind: kind, shape: MapLine(from: q, to: p))
    }

    /// Whose line runs under a fingertip.
    func spoke(near p: CGPoint) -> String? {
        func distance(_ line: MapLine) -> CGFloat {
            let dx = line.to.x - line.from.x, dy = line.to.y - line.from.y, length = dx * dx + dy * dy
            let t = length == 0 ? 0 : min(max(((p.x - line.from.x) * dx + (p.y - line.from.y) * dy) / length, 0), 1)
            return hypot(p.x - line.from.x - t * dx, p.y - line.from.y - t * dy)
        }
        let nearest = spokes.map { (name: $0.other, away: distance($0.shape)) }.min { $0.away < $1.away }
        return nearest.flatMap { $0.away < 22 ? $0.name : nil }
    }
}
