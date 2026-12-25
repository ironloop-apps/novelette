import SwiftUI
import UIKit

// The Cast Map: the book's main people on one map, families and allies together, up to where
// the reader is. Drawn from the saved connections and Who's Who, so it works offline and asks
// nobody anything. Full screen: moving the map must not pull a sheet down.

/// What the map is drawn from.
struct CastMapSource {
    var relations: PublicationRelations
    var who: PublicationWho?
    /// Who it opens on.
    var start: String? = nil
    /// The contents' name for a spine position.
    var label: (Int) -> String?

    var cast: Cast { CastMapLogic.cast(relations: relations, who: who) }

    /// nil when there are too few connections for a map to say more than a list.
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
                    Text("Everyone so far, and how they're connected").font(.footnote).foregroundStyle(.secondary)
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
    /// Presents the map over a reader's panel or a page, in the same colours.
    func castMap(isPresented: Binding<Bool>, source: CastMapSource?) -> some View {
        modifier(CastMapPresenter(shown: isPresented, source: source))
    }
}

private struct CastMapPresenter: ViewModifier {
    @Environment(\.readerSurface) private var surface
    @Environment(\.readerCard) private var card
    @Environment(\.colorScheme) private var scheme
    @Binding var shown: Bool
    let source: CastMapSource?

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $shown) {
            if let source {
                CastMapView(source: source)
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

/// One finished layout, with what it was made for.
private struct CastDrawing {
    var cast: Cast
    var names: [[String]]
    var placement: CastMapLayout.Placement
    /// Which circle each person is in, or nil.
    var circle: [Int?]
}

struct CastMapView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.readerSurface) private var surface
    @Environment(\.readerCard) private var card

    let source: CastMapSource

    @State private var everyone = Cast(people: [], ties: [])
    @State private var story: [Cast] = []
    @State private var drawing: CastDrawing?
    /// The screen it was opened on; turning it or sharing it with another app keeps the map.
    @State private var wide: Bool?
    @State private var count = 0
    /// Kinds of connection picked in the legend; none picked shows them all.
    @State private var picked: Set<RelationKind> = []
    @State private var selected: String?
    /// VoiceOver starts on the list, which says everything the map shows.
    @State private var asList = UIAccessibility.isVoiceOverRunning
    @State private var opened: String?
    @State private var camera = CastCamera()
    @State private var legendHeight: CGFloat = 0
    @State private var cardHeight: CGFloat = 0

    var body: some View {
        NavigationStack {
            Group {
                if asList { list } else { map }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { legend }
            .themedBackground()
            // The map is no list: without a colour of its own the navigation stack paints white.
            .background((surface ?? Color(.systemGroupedBackground)).ignoresSafeArea())
            .navigationTitle("Cast Map")
            .modifier(CastSubtitle(text: source.label(source.relations.upto).map { "Up to \($0)" }))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        selected = nil
                        withAnimation(reduceMotion ? nil : .snappy) { asList.toggle() }
                    } label: {
                        Label(asList ? "Show Map" : "Show List", systemImage: asList ? "map" : "list.bullet")
                    }
                    .keyboardShortcut("l", modifiers: .command)
                    .accessibilityIdentifier("castmap.mode")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("castmap.done")
                }
            }
            .navigationDestination(item: $opened) { person in
                CharacterConnectionsView(person: person, relations: source.relations, label: source.label, surface: surface)
            }
        }
        // In the list as well as on the map.
        .background {
            Button("Close") { if opened != nil { opened = nil } else if selected != nil { selected = nil } else { dismiss() } }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .task(id: count) { await draw() }
    }

    // MARK: Layout

    private func draw() async {
        let wide = self.wide ?? (sizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad)
        if self.wide == nil {
            self.wide = wide
            everyone = source.cast
            selected = source.start
            count = CastMapLogic.firstCount(wide: wide)
            return // the new count starts this again
        }
        let everyone = self.everyone, wanted = count, relations = source.relations, who = source.who, had = story
        let result = await Task.detached(priority: .userInitiated) { () -> (CastDrawing, [Cast]) in
            let story = had.isEmpty ? CastMapLogic.story(relations: relations, who: who) : had
            let cast = CastMapLogic.shown(everyone, count: wanted)
            let names = cast.people.map { CastMapLogic.nameLines($0.name) }
            let placement = CastMapLayout.place(cast, sizes: names.map(CastDrawingStyle.size), aspect: CastMapLayout.aspect(wide: wide), story: story)
            var circle = [Int?](repeating: nil, count: cast.people.count)
            for (i, people) in placement.circles.enumerated() { for p in people { circle[p] = i } }
            return (CastDrawing(cast: cast, names: names, placement: placement, circle: circle), story)
        }.value
        guard !Task.isCancelled else { return }
        story = result.1
        if let selected, !result.0.cast.people.contains(where: { $0.name == selected }) { self.selected = nil }
        withAnimation(.easeInOut(duration: 0.25)) { drawing = result.0 }
    }

    private var allShown: Bool { (drawing?.cast.people.count ?? 0) >= everyone.people.count || count >= everyone.people.count }

    // MARK: Map

    private var map: some View {
        ZStack {
            if let drawing {
                CastCanvas(drawing: drawing, camera: camera, picked: picked, selected: selected, card: card)
                    .id(drawing.cast.people.count)
                    .transition(.opacity)
                CastScroll(drawing: drawing, camera: camera, bottom: cardHeight, still: reduceMotion) { person in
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
        .overlay(alignment: .bottom) { controls }
        .background { shortcuts }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("castmap.map")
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
                        .accessibilityIdentifier("castmap.person.\(person.name)")
                        .position(x: frame.midX, y: frame.midY)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack {
                if everyone.people.count > CastMapLogic.firstCount(wide: wide ?? false) {
                    Button(allShown ? "Show Fewer" : "Show More") {
                        let wide = self.wide ?? false
                        count = allShown ? CastMapLogic.firstCount(wide: wide) : count + CastMapLogic.step(wide: wide)
                    }
                    .font(.subheadline.weight(.semibold))
                    .glassButton()
                    .accessibilityValue("\(drawing?.cast.people.count ?? 0) of \(everyone.people.count) shown")
                    .accessibilityIdentifier("castmap.more")
                }
                Spacer()
                Button { camera.fit() } label: {
                    Label("Fit to Screen", systemImage: "arrow.up.left.and.down.right.magnifyingglass")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .glassButton()
                .keyboardShortcut("0", modifiers: .command)
                .accessibilityIdentifier("castmap.fit")
            }
            if let drawing, let i = drawing.cast.people.firstIndex(where: { $0.name == selected }) {
                personCard(drawing, i)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
    }

    private func personCard(_ drawing: CastDrawing, _ i: Int) -> some View {
        let person = drawing.cast.people[i]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(person.name).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button { withAnimation(reduceMotion ? nil : .snappy) { selected = nil } } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("castmap.card.close")
            }
            if let description = person.description, !description.isEmpty {
                Text(description).font(.subheadline).lineLimit(4)
            }
            Text(CastMapLogic.summary(of: i, in: drawing.cast)).font(.caption).foregroundStyle(.secondary)
            Button { opened = person.name } label: {
                Label("Connections", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("castmap.card.connections")
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 6)
        .frame(maxWidth: 460, alignment: .leading)
        .glassSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("castmap.card")
    }

    /// Zoom from a keyboard.
    private var shortcuts: some View {
        Group {
            Button("Zoom In") { camera.zoom(by: 1.4) }.keyboardShortcut("+", modifiers: .command)
            Button("Zoom In") { camera.zoom(by: 1.4) }.keyboardShortcut("=", modifiers: .command)
            Button("Zoom Out") { camera.zoom(by: 1 / 1.4) }.keyboardShortcut("-", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: Legend

    /// What the lines mean, and a filter: picking kinds shows only those.
    private var legend: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(CastMapLogic.legend(everyone), id: \.self) { kind in chip(kind) }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            Text("Names in the same colour are in the same group. AI can make mistakes.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .readerFieldBar()
    }

    private func chip(_ kind: RelationKind) -> some View {
        let on = picked.contains(kind)
        return Button {
            withAnimation(reduceMotion ? nil : .snappy) {
                if on { picked.remove(kind) } else { picked.insert(kind) }
            }
        } label: {
            HStack(spacing: 6) {
                Path { $0.move(to: CGPoint(x: 0, y: 4)); $0.addLine(to: CGPoint(x: 18, y: 4)) }
                    .stroke(kind.color, style: CastDrawingStyle.stroke(kind, width: 2.5))
                    .frame(width: 18, height: 8)
                Text(kind.sectionTitle).font(.footnote.weight(.medium)).foregroundStyle(Color.primary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(kind.color.opacity(on ? 0.22 : 0), in: Capsule())
            .background(card ?? Color(.secondarySystemGroupedBackground), in: Capsule())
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

    // MARK: List

    /// Everything the map says, in words: everyone, most important first.
    private var list: some View {
        let rows = everyone.people.enumerated().filter { i, _ in
            picked.isEmpty || everyone.ties.contains { ($0.a == i || $0.b == i) && CastMapLogic.drawn($0, picked: picked) != nil }
        }
        return List {
            Group {
                ForEach(rows, id: \.element.id) { i, person in
                    Button { opened = person.name } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(person.name).font(.headline).foregroundStyle(Color.primary)
                                if let description = person.description, !description.isEmpty {
                                    Text(description).font(.subheadline).foregroundStyle(Color.primary)
                                }
                                Text(CastMapLogic.summary(of: i, in: everyone)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Opens their connections")
                    .accessibilityIdentifier("castmap.row.\(person.name)")
                }
            }
            .readerCards()
        }
        .readerSurfaceInside()
        .accessibilityIdentifier("castmap.list")
    }

    private struct CastSubtitle: ViewModifier {
        let text: String?
        func body(content: Content) -> some View {
            if #available(iOS 26, *), let text { content.navigationSubtitle(text) } else { content }
        }
    }
}

// MARK: Drawing

private enum CastDrawingStyle {
    static let fontSize: CGFloat = 12
    static let lineHeight: CGFloat = 15

    /// The room a name takes on the map, before zooming.
    static func size(_ lines: [String]) -> CastMapLayout.Size {
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let width = lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return CastMapLayout.Size(width: Double(max(width.rounded(.up) + 20, 36)), height: Double(CGFloat(lines.count) * lineHeight + 12))
    }

    /// Rivals and enemies are dashed, so the lines don't rest on colour alone.
    static func stroke(_ kind: RelationKind, width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: kind == .enemy || kind == .rival ? [5, 4.5] : [])
    }

    /// The shades of people who belong together; none of them a line's colour.
    static let shades: [Color] = [.purple, .brown, .yellow, .cyan, .mint, Color(red: 0.75, green: 0.45, blue: 0.75), Color(red: 0.55, green: 0.65, blue: 0.3)]
}

/// Draws at the camera's zoom rather than being scaled by it, so names stay sharp.
private struct CastCanvas: View {
    let drawing: CastDrawing
    let camera: CastCamera
    let picked: Set<RelationKind>
    let selected: String?
    let card: Color?

    var body: some View {
        let scale = camera.scale, origin = camera.origin
        let people = drawing.cast.people, ties = drawing.cast.ties
        let chosen = people.firstIndex { $0.name == selected }
        // Who stays bright: the picked person and theirs, or whoever has a line left showing.
        var bright = Set<Int>()
        for tie in ties where CastMapLogic.drawn(tie, picked: picked) != nil && (chosen == nil || tie.a == chosen || tie.b == chosen) {
            bright.insert(tie.a); bright.insert(tie.b)
        }
        if let chosen { bright.insert(chosen) }
        let base = card ?? Color(.secondarySystemGroupedBackground)

        return Canvas { context, size in
            guard scale > 0 else { return }
            context.translateBy(x: origin.x, y: origin.y)
            context.scaleBy(x: scale, y: scale)
            let seen = CGRect(x: -origin.x / scale, y: -origin.y / scale, width: size.width / scale, height: size.height / scale)

            // Highlighted lines last, over the faded ones.
            for front in [false, true] {
                for (i, tie) in ties.enumerated() {
                    guard let kind = CastMapLogic.drawn(tie, picked: picked) else { continue }
                    let mine = chosen == nil || tie.a == chosen || tie.b == chosen
                    guard mine == front else { continue }
                    let strong = chosen != nil && mine
                    context.stroke(Self.path(drawing.placement.lines[i]), with: .color(kind.color.opacity(strong ? 1 : mine ? 0.7 : 0.12)),
                                   style: CastDrawingStyle.stroke(kind, width: strong ? 2.6 : 1.7))
                }
            }
            for (i, person) in people.enumerated() {
                let rect = drawing.placement.names[i].cgRect
                guard rect.intersects(seen) else { continue }
                let shape = RoundedRectangle(cornerRadius: person.isGroup ? 5 : 12, style: .continuous).path(in: rect)
                let lit = bright.contains(i)
                context.fill(shape, with: .color(base))
                if let circle = drawing.circle[i] {
                    context.fill(shape, with: .color(CastDrawingStyle.shades[circle % CastDrawingStyle.shades.count].opacity(lit ? 0.24 : 0.08)))
                }
                context.stroke(shape, with: .color(i == chosen ? .accentColor : .secondary.opacity(lit ? 0.55 : 0.2)), lineWidth: i == chosen ? 2.4 : 1)
                let lines = drawing.names[i]
                for (row, line) in lines.enumerated() {
                    let y = rect.midY + (CGFloat(row) - CGFloat(lines.count - 1) / 2) * CastDrawingStyle.lineHeight
                    context.draw(Text(line).font(.system(size: CastDrawingStyle.fontSize, weight: .semibold))
                        .foregroundColor(.primary.opacity(lit ? 1 : 0.35)), at: CGPoint(x: rect.midX, y: y))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The line with its bends rounded off.
    private static func path(_ points: [CastMapLayout.Point]) -> Path {
        let at = points.map { CGPoint(x: $0.x, y: $0.y) }
        var path = Path()
        guard let first = at.first, let last = at.last else { return path }
        path.move(to: first)
        for i in at.indices.dropFirst().dropLast() { path.addArc(tangent1End: at[i], tangent2End: at[i + 1], radius: 8) }
        path.addLine(to: last)
        return path
    }
}

// MARK: Moving about

private extension CastMapLayout.Rect {
    var cgRect: CGRect { CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width), height: CGFloat(height)) }
}

/// Where the map is on the screen. The scroll view below sets it; the drawing follows.
@MainActor
@Observable
final class CastCamera {
    fileprivate(set) var scale: CGFloat = 0
    fileprivate(set) var origin = CGPoint.zero
    @ObservationIgnored fileprivate weak var view: CastScrollView?

    func onScreen(_ r: CastMapLayout.Rect) -> CGRect {
        let rect = r.cgRect
        return CGRect(x: rect.minX * scale + origin.x, y: rect.minY * scale + origin.y, width: rect.width * scale, height: rect.height * scale)
    }
    func fit() { view?.fit() }
    func zoom(by factor: CGFloat) { view?.zoom(by: factor) }
}

/// A scroll view with nothing in it: the system's own feel for panning and pinching.
private struct CastScroll: UIViewRepresentable {
    let drawing: CastDrawing
    let camera: CastCamera
    /// What the buttons and the card cover at the bottom.
    let bottom: CGFloat
    /// Reduce Motion: jumps instead of gliding.
    let still: Bool
    let select: (String?) -> Void

    func makeUIView(context: Context) -> CastScrollView {
        let view = CastScrollView()
        view.camera = camera
        camera.view = view
        return view
    }

    func updateUIView(_ view: CastScrollView, context: Context) {
        view.still = still
        view.tapped = { point in
            // The nearest name within a fingertip of the tap.
            var best: (name: String, distance: CGFloat)?
            for (i, person) in drawing.cast.people.enumerated() {
                let r = camera.onScreen(drawing.placement.names[i])
                let distance = hypot(max(r.minX - point.x, 0, point.x - r.maxX), max(r.minY - point.y, 0, point.y - r.maxY))
                if distance < 14, distance < best?.distance ?? .infinity { best = (person.name, distance) }
            }
            // The first tap of a double tap on empty space must not put the card away.
            view.later?.cancel()
            guard best != nil else {
                let away = DispatchWorkItem { select(nil) }
                view.later = away
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: away)
                return
            }
            select(best?.name)
            if let best, let i = drawing.cast.people.firstIndex(where: { $0.name == best.name }) { view.wanted = drawing.placement.names[i].cgRect }
        }
        let size = CGSize(width: drawing.placement.size.width, height: drawing.placement.size.height)
        let lead = drawing.placement.names.first.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
        view.show(size: size, lead: lead, names: drawing.placement.names.count, bottom: bottom)
    }
}

private final class CastScrollView: UIScrollView, UIScrollViewDelegate {
    weak var camera: CastCamera?
    var tapped: ((CGPoint) -> Void)?
    var still = false
    /// The name just tapped: kept clear of the card that comes up for it.
    var wanted: CGRect?
    /// Putting the card away, unless a second tap follows.
    var later: DispatchWorkItem?

    private let sheet = UIView()
    private var size = CGSize.zero
    private var lead = CGPoint.zero
    private var names = 0
    private var covered: CGFloat = 0
    /// What the buttons alone cover, which the whole map is fitted above.
    private var buttons: CGFloat = 0
    private var laidOut = CGSize.zero
    private var arranging = false
    private var glide: (link: CADisplayLink, start: CFTimeInterval, from: (CGFloat, CGPoint), to: (CGFloat, CGPoint))?

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        backgroundColor = .clear
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        // The drawing can't follow the system's snap back from too far in or out.
        bouncesZoom = false
        decelerationRate = .normal
        sheet.backgroundColor = .clear
        addSubview(sheet)
        let once = UITapGestureRecognizer(target: self, action: #selector(tap))
        let twice = UITapGestureRecognizer(target: self, action: #selector(doubleTap))
        twice.numberOfTapsRequired = 2
        addGestureRecognizer(once)
        addGestureRecognizer(twice)
    }

    required init?(coder: NSCoder) { nil }

    func show(size: CGSize, lead: CGPoint, names: Int, bottom: CGFloat) {
        if size != self.size || names != self.names {
            self.size = size
            self.lead = lead
            self.names = names
            covered = bottom
            if buttons == 0 || bottom < buttons { buttons = bottom }
            laidOut = .zero
            setNeedsLayout()
        } else if bottom != covered {
            covered = bottom
            // The buttons' height comes in just after the map: fit it again above them.
            if buttons == 0 || bottom < buttons { buttons = bottom; laidOut = .zero }
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, size.width > 0 else { return }
        arranging = true
        defer { arranging = false }
        if bounds.size != laidOut {
            laidOut = bounds.size
            start()
        } else if contentInset != insets(zoomScale) {
            contentInset = insets(zoomScale)
        }
        if let r = wanted, covered > buttons {
            wanted = nil
            uncover(r)
        }
        // Not while SwiftUI is still laying out what draws from it.
        DispatchQueue.main.async { [weak self] in self?.report() }
    }

    // MARK: Zoom

    private var fitScale: CGFloat {
        min(bounds.width / size.width, max(bounds.height - buttons, 80) / size.height, 1.4)
    }
    /// The smallest zoom names are still easy to read at, larger for larger text.
    private var readable: CGFloat { 0.8 * min(max(UIFontMetrics.default.scaledValue(for: 100) / 100, 1), 1.8) }

    /// The whole map if its names can be read that small, or as near as they can, around the
    /// book's main person.
    private func start() {
        stopGlide()
        minimumZoomScale = 0.01
        maximumZoomScale = 10
        zoomScale = 1
        sheet.frame = CGRect(origin: .zero, size: size)
        contentSize = size
        let scale = max(fitScale, readable)
        zoomScale = scale
        minimumZoomScale = fitScale
        maximumZoomScale = max(3, fitScale * 2)
        contentInset = insets(scale)
        contentOffset = offset(centring: scale > fitScale ? lead : CGPoint(x: size.width / 2, y: size.height / 2), at: scale)
    }

    /// Centres a map smaller than the screen in what isn't covered.
    private func insets(_ scale: CGFloat) -> UIEdgeInsets {
        let h = max(0, (bounds.width - size.width * scale) / 2)
        let v = max(0, (bounds.height - buttons - size.height * scale) / 2)
        return UIEdgeInsets(top: v, left: h, bottom: v + covered, right: h)
    }

    /// The offset that puts a point of the map in the middle of what isn't covered, within the map.
    private func offset(centring p: CGPoint, at scale: CGFloat) -> CGPoint {
        let inset = insets(scale)
        let x = p.x * scale - bounds.width / 2, y = p.y * scale - (bounds.height - covered) / 2
        let right = max(size.width * scale + inset.right - bounds.width, -inset.left)
        let bottom = max(size.height * scale + inset.bottom - bounds.height, -inset.top)
        return CGPoint(x: min(max(x, -inset.left), right), y: min(max(y, -inset.top), bottom))
    }

    private var centre: CGPoint {
        CGPoint(x: (contentOffset.x + bounds.width / 2) / zoomScale, y: (contentOffset.y + (bounds.height - covered) / 2) / zoomScale)
    }

    func fit() { go(to: fitScale, centring: CGPoint(x: size.width / 2, y: size.height / 2)) }

    func zoom(by factor: CGFloat) { go(to: zoomScale * factor, centring: centre) }

    private func uncover(_ r: CGRect) {
        // A double tap is still zooming in on it: arrive with it in the clear.
        if let glide { return go(to: glide.to.0, centring: CGPoint(x: r.midX, y: r.midY)) }
        let top = r.minY * zoomScale - contentOffset.y, bottom = r.maxY * zoomScale - contentOffset.y
        let left = r.minX * zoomScale - contentOffset.x, right = r.maxX * zoomScale - contentOffset.x
        if top < 8 || bottom > bounds.height - covered - 8 || left < 0 || right > bounds.width {
            go(to: zoomScale, centring: CGPoint(x: r.midX, y: r.midY))
        }
    }

    private func go(to wanted: CGFloat, centring p: CGPoint) {
        guard size.width > 0, bounds.width > 0 else { return }
        stopGlide()
        let scale = min(max(wanted, minimumZoomScale), maximumZoomScale)
        if still { return move(scale, p) }
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        glide = (link, CACurrentMediaTime(), (zoomScale, centre), (scale, p))
    }

    private func move(_ scale: CGFloat, _ p: CGPoint) {
        zoomScale = scale
        contentInset = insets(scale)
        contentOffset = offset(centring: p, at: scale)
        report()
    }

    @objc private func step() {
        guard let glide else { return }
        let t = min(CGFloat((CACurrentMediaTime() - glide.start) / 0.32), 1)
        let e = 1 - (1 - t) * (1 - t) * (1 - t)
        let (from, to) = (glide.from, glide.to)
        let growth: CGFloat = pow(to.0 / from.0, e)
        let x = from.1.x + (to.1.x - from.1.x) * e, y = from.1.y + (to.1.y - from.1.y) * e
        move(from.0 * growth, CGPoint(x: x, y: y))
        if t >= 1 { stopGlide() }
    }

    private func stopGlide() {
        glide?.link.invalidate()
        glide = nil
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { stopGlide() }
    }

    // MARK: Touches

    @objc private func tap(_ recognizer: UITapGestureRecognizer) {
        let p = recognizer.location(in: self)
        tapped?(CGPoint(x: p.x - contentOffset.x, y: p.y - contentOffset.y))
        setNeedsLayout()
    }

    @objc private func doubleTap(_ recognizer: UITapGestureRecognizer) {
        later?.cancel()
        let near = max(1.6, fitScale * 1.8)
        if zoomScale < near - 0.05 { go(to: near, centring: recognizer.location(in: sheet)) } else { fit() }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { sheet }
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { stopGlide() }
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { stopGlide() }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { if !arranging { report() } }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        contentInset = insets(zoomScale)
        if !arranging { report() }
    }

    private func report() {
        guard let camera, laidOut != .zero else { return }
        let origin = CGPoint(x: -contentOffset.x, y: -contentOffset.y)
        if camera.scale != zoomScale { camera.scale = zoomScale }
        if camera.origin != origin { camera.origin = origin }
    }
}
