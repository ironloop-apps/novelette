import SwiftUI
import UIKit

// The drawing of everybody on the Cast Map, and the scroll view it moves in. It draws at the zoom it
// is seen at, so names stay sharp and the same size, and appear as one goes nearer. Where everything
// stands, and which name has room at which zoom, is decided in Core/WholeMap.swift.

/// The sizes the names are written in: the reader's own text size, within bounds. Larger names come
/// at a nearer zoom, none is ever cut.
struct MapLetters: Equatable, Sendable {
    var name: CGFloat
    var label: CGFloat
    var word: CGFloat

    @MainActor init() {
        let scale = min(max(UIFontMetrics.default.scaledValue(for: 100) / 100, 0.9), 1.8)
        name = 12 * scale
        label = 11.5 * scale
        word = 11 * scale
    }

    static func size(_ lines: [String], _ size: CGFloat, _ weight: UIFont.Weight) -> MapShape.Size {
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        let width = lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return MapShape.Size(width: Double(width.rounded(.up) + 4), height: Double((CGFloat(lines.count) * size * 1.2).rounded(.up) + 1))
    }
}

/// Everybody in their place, measured and ready to be drawn.
struct WholePicture: Sendable {
    /// Another one for another cast or another text size, not for another window.
    let id = UUID()
    let cast: Cast
    /// As it was laid out, the same in every window.
    let raw: WholeMap
    /// As this window shows it (`fitted`), and how that comes from `raw`.
    private(set) var map: WholeMap
    private(set) var fit = WholeMap.Fit()
    let plates: WholeMap.Plates
    let groups: [PeopleGroup]
    let groupOf: [Int?]
    let letters: MapLetters
    let names: [[String]]
    let sizes: [MapShape.Size]
    let radii: [Double]
    private(set) var labels: [NameLevels.Label] = []
    /// The soft ground under each group, in the map's own measure.
    private(set) var grounds: [Path] = []

    init(_ all: MapCast, kept: [String: WholeMap.Home], wide: Bool, letters: MapLetters) {
        cast = all.cast
        groups = all.groups
        groupOf = all.groupOf
        self.letters = letters
        let radii = NameLevels.radii(all.cast), names = all.cast.people.map { CastMapLogic.nameLines($0.name) }
        let sizes = names.map { MapLetters.size($0, letters.name, .semibold) }
        let titles = all.groups.map { MapLetters.size([$0.name], letters.label, .bold) }
        func plates(_ map: WholeMap) -> WholeMap.Plates { WholeMap.Plates(names: sizes, radii: radii, labels: map.areas.map { titles[$0.group] }) }
        let raw = WholeMap.place(all.cast, groups: all.groups, kept: kept, wide: wide, plates: plates)
        self.raw = raw
        map = raw
        self.plates = plates(raw)
        self.radii = radii
        self.names = names
        self.sizes = sizes
        draw()
    }

    /// The same for a window of this size: everybody and every name on the screen, and no side of it empty.
    func fitted(to view: CGSize) -> WholePicture {
        let seen = raw.fitted(to: MapShape.Size(width: Double(view.width), height: Double(view.height)), plates: plates)
        var out = self
        out.map = seen.map
        out.fit = seen.fit
        out.draw()
        return out
    }

    private mutating func draw() {
        labels = zip(map.areas, plates.labels).map { area, size in
            NameLevels.Label(at: area.label, size: size, radius: area.top.map { radii[$0] }.max() ?? 0)
        }
        let ground = WholeMap.ground, corner = CGSize(width: 24, height: 24)
        grounds = map.areas.map { area in
            var path = Path()
            for p in area.members {
                let at = map.places[p]
                path.addRoundedRect(in: CGRect(x: at.x + ground.x * fit.stretchX, y: at.y + ground.y * fit.stretchY, width: ground.width * fit.stretchX, height: ground.height * fit.stretchY),
                                    cornerSize: corner, style: .continuous)
            }
            // Under its name as well.
            let xs = area.top.map { map.places[$0].x }, side = ground.width / 2 * fit.stretchX, left = (xs.min() ?? 0) - side, right = (xs.max() ?? 0) + side
            path.addRoundedRect(in: CGRect(x: left, y: area.label.y - WholeMap.groundTop * fit.stretchY, width: right - left, height: 72 * fit.stretchY), cornerSize: corner, style: .continuous)
            return path
        }
    }

    func line(_ i: Int) -> Path {
        let tie = cast.ties[i], a = map.places[tie.a], b = map.places[tie.b], bend = map.bends[i]
        var path = Path()
        path.move(to: CGPoint(x: a.x, y: a.y))
        path.addQuadCurve(to: CGPoint(x: b.x, y: b.y), control: CGPoint(x: bend.x, y: bend.y))
        return path
    }
}

/// Who or what is chosen on the map: places in the cast's people and ties.
enum MapChoice: Hashable {
    case person(Int), tie(Int)
}

/// How the picture looks with somebody chosen, or some kinds of tie: worked out when that changes, not
/// for every frame.
struct MapLook {
    struct Lines { var kind: RelationKind; var path: MapStrokes }
    struct Word { var tie: Int; var text: String; var kind: RelationKind; var size: MapShape.Size }

    var bright: [Bool]
    /// Nobody is chosen: the lines between groups are lighter than the ones inside.
    var calm = true
    var faint = MapStrokes()
    var between: [Lines] = []
    var inside: [Lines] = []
    var strong: [Lines] = []
    /// From which zoom each name is written; nil: not at all.
    var names: [Double?]
    var labels: [Double?]
    var words: [Word] = []
    /// The lines a finger can mean from any distance.
    var mine: [Int] = []
    /// And those it can mean from near.
    var others: [Int] = []

    /// `told`: what the chosen person is to each of the others, for the words on their lines.
    init(_ picture: WholePicture, chosen: MapChoice?, kinds: Set<RelationKind>, told: [PersonTie]) {
        let cast = picture.cast, everybody = chosen == nil && kinds.isEmpty
        bright = [Bool](repeating: everybody, count: cast.people.count)
        var lines: [(front: Int, kind: RelationKind, path: Path)] = []
        let words = Dictionary(told.map { (TieLogic.key($0.other), $0) }, uniquingKeysWith: { a, _ in a })
        for (i, tie) in cast.ties.enumerated() {
            // Between two chosen people the filter doesn't matter: that line was asked for.
            let asked = chosen == .tie(i)
            guard let kind = CastMapLogic.drawn(tie, picked: asked ? [] : kinds) else { continue }
            let own: Bool
            switch chosen {
            case .person(let p)?: own = tie.a == p || tie.b == p
            case .tie?: own = asked
            case nil: own = true
            }
            if own, !everybody { bright[tie.a] = true; bright[tie.b] = true }
            let path = picture.line(i)
            if !own {
                faint.add(path)
            } else if chosen != nil {
                lines.append((2, kind, path))
                mine.append(i)
                if case .person(let p)? = chosen {
                    let other = cast.people[tie.a == p ? tie.b : tie.a].name
                    let text = words[TieLogic.key(other)].map { $0.short } ?? ""
                    let said = text.isEmpty ? (kind == .other ? "" : kind.shortLabel) : text
                    if !said.isEmpty {
                        let size = MapLetters.size([said], picture.letters.word, .medium)
                        self.words.append(Word(tie: i, text: said, kind: kind, size: MapShape.Size(width: size.width + 14, height: size.height + 2)))
                    }
                }
            } else {
                let together = picture.groupOf[tie.a] != nil && picture.groupOf[tie.a] == picture.groupOf[tie.b]
                lines.append((together ? 1 : 0, kind, path))
                others.append(i)
            }
        }
        if case .person(let p)? = chosen { bright[p] = true }
        calm = chosen == nil
        func gathered(_ front: Int) -> [Lines] {
            RelationKind.allCases.compactMap { kind in
                var all = MapStrokes()
                for line in lines where line.front == front && line.kind == kind { all.add(line.path) }
                return all.isEmpty ? nil : Lines(kind: kind, path: all)
            }
        }
        between = gathered(0); inside = gathered(1); strong = gathered(2)

        // Names: everybody's, or only of those meant, who then have more room.
        let lit = bright
        var order = NameLevels.order(cast).filter { lit[$0] }
        var leading = NameLevels.leading
        switch chosen {
        case .person(let p)?: order.removeAll { $0 == p }; order.insert(p, at: 0); leading = 1
        case .tie?: leading = 2
        case nil: break
        }
        let shown = picture.map.areas.map { area in everybody || (chosen == nil && picture.groups[area.group].members.contains { lit[$0] }) }
        let labelled = picture.labels.indices.filter { shown[$0] }
        let levels = NameLevels.levels(places: picture.map.places, radii: picture.radii, names: picture.sizes, order: order, dots: order, labels: labelled.map { picture.labels[$0] },
                                       leading: leading, near: chosen == nil ? NameLevels.near / (picture.fit.stretchX * picture.fit.stretchY).squareRoot() : 0)
        names = levels.people
        var tops = [Double?](repeating: nil, count: picture.labels.count)
        for (i, level) in zip(labelled, levels.labels) { tops[i] = level }
        labels = tops
    }
}

extension MapLook {
    /// nil: they are not on this map.
    func subject(_ picture: WholePicture, chosen: MapChoice, page: Set<Int>) -> MapSight.Subject? {
        let ties = picture.cast.ties, words = Dictionary(self.words.map { ($0.tie, $0.size) }, uniquingKeysWith: { a, _ in a })
        let lines = mine.map { MapSight.Subject.Line(a: ties[$0].a, b: ties[$0].b, bend: picture.map.bends[$0], word: words[$0] ?? MapShape.Size(width: 4, height: 4)) }
        switch chosen {
        case .person(let i):
            guard bright.indices.contains(i) else { return nil }
            return MapSight.Subject(chosen: [i], tied: bright.indices.filter { bright[$0] && $0 != i }, here: page, lines: lines)
        case .tie(let i):
            guard ties.indices.contains(i) else { return nil }
            return MapSight.Subject(chosen: [ties[i].a, ties[i].b], here: page, lines: lines)
        }
    }
}

/// Lines drawn alike. Near by most of a large map is off the screen, and stroking it all the same for
/// every frame is what a map of hundreds of people would stutter on.
struct MapStrokes {
    private var all = Path()
    private var parts: [(box: CGRect, path: Path)] = []
    private var box = CGRect.null

    var isEmpty: Bool { parts.isEmpty }

    mutating func add(_ path: Path) {
        // A straight line has a box without a height.
        let around = path.boundingRect.insetBy(dx: -2, dy: -2)
        all.addPath(path)
        parts.append((around, path))
        box = box.union(around)
    }

    /// The ones that touch a part of the map.
    func seen(in view: CGRect) -> Path {
        if view.contains(box) { return all }
        var some = Path()
        for part in parts where part.box.intersects(view) { some.addPath(part.path) }
        return some
    }
}

// MARK: Drawing

enum CastDrawingStyle {
    /// Rivals and enemies are dashed, so the lines don't rest on colour alone.
    static func stroke(_ kind: RelationKind, width: CGFloat, zoom: CGFloat = 1) -> StrokeStyle {
        StrokeStyle(lineWidth: width / zoom, lineCap: .round, lineJoin: .round, dash: kind == .enemy || kind == .rival ? [5 / zoom, 4.5 / zoom] : [])
    }

    /// The colour of a group, the same wherever it is seen. Steps of the golden angle: neighbours in
    /// the list are far apart in colour, however many groups there are.
    static func shade(_ group: Int) -> Color {
        Color(hue: (0.08 + Double(group) * 0.381966).truncatingRemainder(dividingBy: 1), saturation: 0.55, brightness: 0.75)
    }

    /// A name fades in over a little more zoom than it needs.
    static func shown(_ level: Double?, at zoom: Double) -> Double {
        guard let level, zoom >= level - 1e-6 else { return 0 }
        return level <= 0 ? 1 : min(1, 0.25 + (zoom / level - 1) * 12)
    }
}

/// Draws at the camera's zoom rather than being scaled by it.
struct WholeCanvas: View {
    let picture: WholePicture
    let look: MapLook
    let camera: CastCamera
    let chosen: MapChoice?
    /// Who is on the page being read.
    let page: Set<Int>
    let surface: Color

    var body: some View {
        let scale = camera.scale, origin = camera.origin
        return Canvas { context, size in
            guard scale > 0 else { return }
            var map = context
            map.translateBy(x: origin.x, y: origin.y)
            map.scaleBy(x: scale, y: scale)
            let seen = CGRect(x: -origin.x / scale, y: -origin.y / scale, width: size.width / scale, height: size.height / scale)
            for (i, ground) in picture.grounds.enumerated() where ground.boundingRect.intersects(seen) {
                let group = picture.map.areas[i].group
                map.fill(ground, with: .color(CastDrawingStyle.shade(group).opacity(look.calm ? 0.16 : 0.09)))
            }
            // The meant lines last, over the others.
            map.stroke(look.faint.seen(in: seen), with: .color(.secondary.opacity(0.13)), lineWidth: 1 / scale)
            for lines in look.between { map.stroke(lines.path.seen(in: seen), with: .color(lines.kind.color.opacity(0.3)), style: CastDrawingStyle.stroke(lines.kind, width: 1.2, zoom: scale)) }
            for lines in look.inside { map.stroke(lines.path.seen(in: seen), with: .color(lines.kind.color.opacity(0.8)), style: CastDrawingStyle.stroke(lines.kind, width: 1.8, zoom: scale)) }
            for lines in look.strong { map.stroke(lines.path.seen(in: seen), with: .color(lines.kind.color), style: CastDrawingStyle.stroke(lines.kind, width: 2.6, zoom: scale)) }

            let screen = CGRect(origin: .zero, size: size).insetBy(dx: -90, dy: -50), zoom = Double(scale)
            for (i, person) in picture.cast.people.enumerated() {
                let at = camera.onScreen(picture.map.places[i])
                guard screen.contains(at) else { continue }
                dot(context, i, person, at)
            }
            var written: [MapShape.Rect] = []
            for i in picture.labels.indices {
                let shown = CastDrawingStyle.shown(look.labels[i], at: zoom)
                guard shown > 0 else { continue }
                let rect = picture.label(i, camera)
                written.append(rect)
                guard rect.cgRect.intersects(screen) else { continue }
                context.draw(Text(picture.groups[picture.map.areas[i].group].name).font(.system(size: picture.letters.label, weight: .bold)).foregroundColor(.secondary.opacity(shown)),
                             at: CGPoint(x: rect.midX, y: rect.midY))
            }
            // The first of them last, on top.
            for (i, lines) in picture.names.enumerated().reversed() {
                let shown = CastDrawingStyle.shown(look.names[i], at: zoom)
                guard shown > 0 else { continue }
                let rect = picture.name(i, camera)
                written.append(rect)
                guard rect.cgRect.intersects(screen) else { continue }
                plate(context, rect.cgRect, shown)
                let height = CGFloat(rect.height) / CGFloat(lines.count)
                for (row, line) in lines.enumerated() {
                    context.draw(Text(line).font(.system(size: picture.letters.name, weight: .semibold)).foregroundColor(.primary.opacity(shown)),
                                 at: CGPoint(x: CGFloat(rect.midX), y: CGFloat(rect.minY) + (CGFloat(row) + 0.5) * height))
                }
            }
            words(context, written)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func dot(_ context: GraphicsContext, _ i: Int, _ person: CastPerson, _ at: CGPoint) {
        let r = CGFloat(picture.radii[i] * NameLevels.growth(Double(camera.scale))), lit = look.bright[i]
        let box = CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r)
        func shape(_ by: CGFloat) -> Path {
            let box = box.insetBy(dx: -by, dy: -by)
            return person.isGroup ? Path(roundedRect: box, cornerRadius: 3 + by) : Path(ellipseIn: box)
        }
        // On its own ground, so that no line shows through it.
        context.fill(shape(1.5), with: .color(surface))
        context.fill(shape(0), with: .color((picture.groupOf[i].map(CastDrawingStyle.shade) ?? .gray).opacity(lit ? 1 : 0.28)))
        if chosen == .person(i) {
            context.stroke(shape(3.5), with: .color(.accentColor), lineWidth: 3)
        } else if page.contains(i) {
            context.stroke(shape(2.5), with: .color(.accentColor.opacity(lit ? 1 : 0.4)), lineWidth: 1.8)
        }
    }

    /// Something of the page's colour behind words, or the lines run through them.
    private func plate(_ context: GraphicsContext, _ rect: CGRect, _ shown: Double) {
        context.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(surface.opacity(0.72 * shown)))
    }

    /// What the chosen one is to each of theirs, on the lines.
    private func words(_ context: GraphicsContext, _ written: [MapShape.Rect]) {
        guard !look.words.isEmpty else { return }
        func at(_ p: MapShape.Point) -> MapShape.Point { let p = camera.onScreen(p); return MapShape.Point(x: Double(p.x), y: Double(p.y)) }
        let ties = picture.cast.ties, grow = NameLevels.growth(Double(camera.scale))
        let lines = look.words.map { word in (a: at(picture.map.places[ties[word.tie].a]), bend: at(picture.map.bends[word.tie]), b: at(picture.map.places[ties[word.tie].b])) }
        let dots = look.bright.indices.filter { look.bright[$0] }.map { i -> MapShape.Rect in
            MapShape.Rect(centre: at(picture.map.places[i]), size: MapShape.Size(width: 2 * picture.radii[i] * grow, height: 2 * picture.radii[i] * grow))
        }
        for (word, rect) in zip(look.words, NameLevels.words(lines, sizes: look.words.map(\.size), avoiding: written + dots)) {
            guard let rect else { continue }
            context.fill(Path(roundedRect: rect.cgRect, cornerRadius: CGFloat(rect.height) / 2), with: .color(surface))
            context.fill(Path(ellipseIn: CGRect(x: rect.minX + 3, y: rect.midY - 3, width: 6, height: 6)), with: .color(word.kind.color))
            context.draw(Text(word.text).font(.system(size: picture.letters.word, weight: .medium)).foregroundColor(.primary), at: CGPoint(x: rect.midX + 5, y: rect.midY))
        }
    }
}

extension WholePicture {
    /// Where a name is on the screen, whether or not it is written at this zoom.
    @MainActor func name(_ i: Int, _ camera: CastCamera) -> MapShape.Rect {
        let at = camera.onScreen(map.places[i])
        return NameLevels.rect(sizes[i], under: MapShape.Point(x: Double(at.x), y: Double(at.y)), radius: radii[i] * NameLevels.growth(Double(camera.scale)))
    }
    @MainActor func label(_ i: Int, _ camera: CastCamera) -> MapShape.Rect {
        let at = camera.onScreen(labels[i].at)
        return NameLevels.rect(labels[i].size, over: MapShape.Point(x: Double(at.x), y: Double(at.y)), radius: labels[i].radius * NameLevels.growth(Double(camera.scale)))
    }

    /// Who or what is under a fingertip.
    @MainActor func touched(_ p: CGPoint, _ look: MapLook, _ camera: CastCamera) -> MapTouch? {
        func at(_ p: MapShape.Point) -> MapShape.Point { let p = camera.onScreen(p); return MapShape.Point(x: Double(p.x), y: Double(p.y)) }
        let zoom = Double(camera.scale), grow = NameLevels.growth(zoom)
        // From far out the lines are too close to mean one of them.
        let lines = look.mine + (zoom >= 0.6 ? look.others : [])
        return MapTouch.find(at: MapShape.Point(x: Double(p.x), y: Double(p.y)),
                             dots: map.places.indices.map { (at: at(map.places[$0]), radius: radii[$0] * grow) },
                             names: names.indices.map { CastDrawingStyle.shown(look.names[$0], at: zoom) > 0 ? name($0, camera) : nil },
                             labels: labels.indices.map { CastDrawingStyle.shown(look.labels[$0], at: zoom) > 0 ? label($0, camera) : nil },
                             lines: lines.map { (tie: $0, a: at(map.places[cast.ties[$0].a]), bend: at(map.bends[$0]), b: at(map.places[cast.ties[$0].b])) })
    }
}

// MARK: Moving about

extension MapShape.Rect {
    var cgRect: CGRect { CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width), height: CGFloat(height)) }
}

/// Where the map is on the screen. The scroll view below sets it; the drawing follows. Kept by the map's
/// first page, so that coming back finds everything where it was.
@MainActor
@Observable
final class CastCamera {
    /// `view`: the size it was seen at; `fit`: how the map was drawn out for that.
    struct Spot: Equatable { var scale: CGFloat; var origin: CGPoint; var view: CGSize; var fit: WholeMap.Fit }

    fileprivate(set) var scale: CGFloat = 0
    fileprivate(set) var origin = CGPoint.zero
    /// Where it came to rest: for what need not follow every frame.
    fileprivate(set) var settled: Spot?
    /// Where to open, instead of on the whole map: as it was left. Taken by the first layout.
    @ObservationIgnored var start: Spot?
    /// Where the map was before somebody was chosen: closing their card goes back there.
    @ObservationIgnored var back: Spot?
    @ObservationIgnored fileprivate weak var view: CastScrollView?

    func onScreen(_ p: MapShape.Point) -> CGPoint { CGPoint(x: CGFloat(p.x) * scale + origin.x, y: CGFloat(p.y) * scale + origin.y) }
    /// The whole map again.
    func fit() { view?.fit() }
    func zoom(by factor: CGFloat) { view?.zoom(by: factor) }
    /// To somebody, near enough to read the names around them; `chosen`: they are already, so no choice
    /// follows. Here and below as the map is laid out, not as one window shows it.
    func fly(to p: MapShape.Point, chosen: Bool = false) { view?.find(p, chosen: chosen) }
    /// To a part of the map, all of it on the screen.
    func fly(to r: MapShape.Rect) { view?.fly(to: r) }
}

extension CastCamera.Spot {
    init(_ spot: CastMapReturn.Spot) {
        self.init(scale: CGFloat(spot.scale), origin: CGPoint(x: spot.originX, y: spot.originY), view: CGSize(width: spot.viewWidth, height: spot.viewHeight), fit: spot.fit ?? WholeMap.Fit())
    }
}

extension CastMapReturn.Spot {
    init(_ spot: CastCamera.Spot) {
        self.init(scale: Double(spot.scale), originX: Double(spot.origin.x), originY: Double(spot.origin.y),
                  viewWidth: Double(spot.view.width), viewHeight: Double(spot.view.height), fit: spot.fit)
    }
}

/// A scroll view with nothing in it: the system's own feel for panning and pinching.
struct CastScroll: UIViewRepresentable {
    let size: CGSize
    let fit: WholeMap.Fit
    let camera: CastCamera
    /// What the card covers, at the foot or at the side.
    let covered: UIEdgeInsets
    /// Whoever or whatever is chosen: they and theirs are seen beside the card.
    let aim: CastScrollView.Aim?
    /// Reduce Motion: jumps instead of gliding.
    let still: Bool
    let tapped: (CGPoint) -> CastScrollView.Tapped
    /// Holding somebody.
    let held: (CGPoint) -> CastScrollView.Held?

    func makeUIView(context: Context) -> CastScrollView {
        let view = CastScrollView()
        view.camera = camera
        camera.view = view
        return view
    }

    func updateUIView(_ view: CastScrollView, context: Context) {
        view.still = still
        view.tapped = tapped
        view.held = held
        view.show(size: size, fit: fit, covered: covered, aim: aim)
    }
}

final class CastScrollView: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
    /// What a tap does.
    enum Tapped {
        /// Somebody, at once.
        case now(() -> Void)
        /// Anything else, unless a second tap follows.
        case later(() -> Void)
    }
    struct Held { var name: String; var at: CGPoint; var menu: MapMenu }
    /// Somebody chosen, and from where to look so that they and theirs are in a part of the window.
    struct Aim {
        let choice: MapChoice
        let subject: MapSight.Subject
        /// nil: the card leaves no room to show anybody in.
        let sight: (_ room: MapShape.Rect, _ now: MapSight) -> MapSight?
    }
    private struct Place { var spot: CastCamera.Spot; var whole: Bool }

    weak var camera: CastCamera?
    var tapped: ((CGPoint) -> Tapped)?
    var held: ((CGPoint) -> Held?)?
    var still = false

    private var aim: Aim?
    /// Before anybody was chosen.
    private var back: Place? { didSet { export() } }
    /// A hand moved the map since: it stays there, until the next choice or the next window.
    private var loose = false { didSet { export() } }
    /// Moved by hand with a card open, when the window became another one: put away and opened again, it
    /// is there again.
    private var left: (spot: CastCamera.Spot, back: Place?)?
    /// Somebody found by search is looked at from here rather than from where the map was.
    private var found: (at: MapShape.Point, fresh: Bool)?
    /// Room outside the map, where the card leaves somebody at its edge no other.
    private var slack = UIEdgeInsets.zero
    /// The zoom of the whole map the last time it was laid out.
    private var fitted: CGFloat = 0
    private var check: DispatchWorkItem?
    private var later: DispatchWorkItem?
    private var rest: DispatchWorkItem?
    private let sheet = UIView()
    private var size = CGSize.zero
    private var drawn = WholeMap.Fit()
    private var covered = UIEdgeInsets.zero
    private var laidOut = CGSize.zero
    /// The map is drawn out in another way than the last time it was laid out.
    private var refitted = false
    /// What is in the middle, for the same after a turn; as the map is laid out.
    private var middle = MapShape.Point(x: 0, y: 0)
    /// Where it stood in windows of other sizes since a hand last moved it: turned and turned back, or
    /// put away and opened again, it is where it was.
    private var stood: [CastCamera.Spot] = []
    private var last: CastCamera.Spot?
    private var arranging = false
    /// The place it was opened at, until a hand moves it: sizes still change while the sheet comes up.
    private var kept: CastCamera.Spot?
    /// Zooms and the points of the map that are at `pivot` on the screen: a card that is measured on the
    /// way doesn't move them.
    private var glide: (link: CADisplayLink, start: CFTimeInterval, pivot: CGPoint, from: (CGFloat, CGPoint), to: (CGFloat, CGPoint))?
    /// Where it was on its way to, when the window changed under it.
    private var heading: (scale: CGFloat, centre: MapShape.Point)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        backgroundColor = .clear
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        // Always its own drag, also with the whole map on the screen: the sheet around it must not take it.
        alwaysBounceVertical = true
        alwaysBounceHorizontal = true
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
        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { nil }

    func show(size: CGSize, fit: WholeMap.Fit, covered: UIEdgeInsets, aim new: Aim?) {
        let old = aim
        if new?.choice != old?.choice, new != nil {
            // From one to the next it is still the same place to go back to.
            if laidOut == .zero {
                back = camera?.back.map { Place(spot: $0, whole: false) }
            } else {
                if old == nil && back == nil || loose { back = here }
                kept = nil
            }
            loose = false
            left = nil
            if found?.fresh == false { found = nil }
            found?.fresh = false
        }
        aim = new
        if new?.subject != old?.subject { setNeedsLayout() }
        if size != self.size || fit != drawn {
            // Where it was going, before the map under it is another one.
            interrupt()
            self.size = size
            drawn = fit
            refitted = true
            setNeedsLayout()
        }
        if covered != self.covered {
            // A card that goes leaves room that may be outside the map.
            if covered.bottom < self.covered.bottom || covered.right < self.covered.right { kept = nil }
            self.covered = covered
            setNeedsLayout()
        }
        if new == nil, old != nil { release() }
    }

    private func export() { camera?.back = loose ? nil : back?.spot }

    private var goal: (scale: CGFloat, offset: CGPoint) {
        guard let glide else { return (zoomScale, contentOffset) }
        let (scale, p) = glide.to
        return (scale, CGPoint(x: p.x * scale - glide.pivot.x, y: p.y * scale - glide.pivot.y))
    }

    /// Where the map is, or where it is on its way to.
    private var here: Place {
        let (scale, offset) = goal
        return Place(spot: CastCamera.Spot(scale: scale, origin: CGPoint(x: -offset.x, y: -offset.y), view: laidOut, fit: drawn), whole: scale <= fitted * 1.01)
    }

    /// The same place in the window there is now.
    private func sight(of place: Place) -> MapSight {
        let spot = place.spot, same = spot.view == bounds.size && spot.fit == drawn
        if place.whole || (same && spot.scale <= fitScale * 1.01) {
            return MapSight(scale: Double(fitScale), origin: MapShape.Point(x: Double(bounds.width - size.width * fitScale) / 2, y: Double(bounds.height - size.height * fitScale) / 2))
        }
        if same { return MapSight(scale: Double(spot.scale), origin: MapShape.Point(x: Double(spot.origin.x), y: Double(spot.origin.y))) }
        let scale = min(max(spot.scale, fitScale), maximumZoomScale), at = CastMapReturn.Spot(spot).middle.map(on) ?? CGPoint(x: size.width / 2, y: size.height / 2)
        // Within the map: this is where it is once the card has gone.
        func within(_ x: CGFloat, _ room: CGFloat, _ all: CGFloat) -> Double { Double(all <= room ? (room - all) / 2 : min(0, max(room - all, x))) }
        return MapSight(scale: Double(scale), origin: MapShape.Point(x: within(bounds.width / 2 - at.x * scale, bounds.width, size.width * scale),
                                                                     y: within(bounds.height / 2 - at.y * scale, bounds.height, size.height * scale)))
    }

    /// From where to look at who is chosen: from where the map was, moved and further out as far as they
    /// and theirs need beside the card. nil: nobody is, their card isn't measured yet, or a hand has the map.
    private var target: MapSight? {
        guard let aim, !loose, covered != .zero else { return nil }
        let room = MapShape.Rect(x: 0, y: 0, width: Double(bounds.width - covered.right), height: Double(bounds.height - covered.bottom))
        var from = back.map(sight) ?? MapSight(scale: Double(zoomScale), origin: MapShape.Point(x: Double(-contentOffset.x), y: Double(-contentOffset.y)))
        if let found {
            let scale = max(from.scale, 1.1), at = drawn.of(found.at)
            from = MapSight(scale: scale, origin: MapShape.Point(x: room.width / 2 - at.x * scale, y: room.height / 2 - at.y * scale))
        }
        return aim.sight(room, from)
    }

    private func follow() {
        guard aim != nil, !loose, covered != .zero, kept == nil, !isTracking, window != nil else { return }
        if back == nil { back = here }
        guard let target else { return }
        let (scale, at) = goal
        if abs(CGFloat(target.scale) - scale) < 0.002 * scale, abs(CGFloat(target.origin.x) + at.x) < 1, abs(CGFloat(target.origin.y) + at.y) < 1 { return }
        go(to: target)
    }

    /// Nobody is chosen any more: back to what was seen before; where a hand moved the map to, it stays.
    private func release() {
        let place = loose ? nil : back
        (back, loose, left, found) = (nil, false, nil, nil)
        if let place, laidOut != .zero {
            // Turned back later, it is there again too.
            if place.spot.view != bounds.size {
                stood.removeAll { $0.view == place.spot.view && $0.fit == place.spot.fit }
                stood.append(place.spot)
            }
            go(to: sight(of: place))
        } else if let to = glide?.to {
            // Started while the card was still there: to the same place in all of the window.
            go(to: to.0, centring: to.1, asked: false)
        } else if laidOut != .zero, !isTracking {
            slack = .zero
            minimumZoomScale = min(fitScale, zoomScale)
            if zoomScale < fitScale { fit() } else if offset(centring: centre, at: zoomScale) != contentOffset { go(to: zoomScale, centring: centre, asked: false) }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, size.width > 0 else { return }
        arranging = true
        defer { arranging = false }
        if bounds.size != laidOut || refitted {
            let first = laidOut == .zero
            laidOut = bounds.size
            refitted = false
            arrange(first: first)
            checkLater()
        } else if contentInset != insets(zoomScale) {
            contentInset = insets(zoomScale)
            // The card has gone: nothing is left standing outside the map.
            if let kept { contentOffset = offset(of: kept) } else if aim == nil || loose, glide == nil, !isTracking, offset(centring: centre, at: zoomScale) != contentOffset { go(to: zoomScale, centring: centre, asked: false) }
        }
        follow()
        // Not while SwiftUI is still laying out what draws from it.
        DispatchQueue.main.async { [weak self] in self?.report() }
    }

    /// A map opened again as it was left stays so. In another window than it was left in, once that has
    /// its size, the chosen one and theirs are shown beside the card as after any turn.
    private func checkLater() {
        check?.cancel()
        guard kept != nil, aim != nil, window != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.window != nil, let kept = self.kept, kept.view != self.bounds.size else { return }
            self.kept = nil
            self.follow()
        }
        check = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        checkLater()
        setNeedsLayout()
    }

    // MARK: Zoom

    private var fitScale: CGFloat { min(bounds.width / size.width, bounds.height / size.height, CGFloat(WholeMap.nearest)) }

    /// The whole map; or, when the screen turned, what was looked at before.
    private func arrange(first: Bool) {
        // On its way to somebody it goes on to them in the new window.
        let flying = glide != nil && aim != nil && !loose
        interrupt()
        let scale = zoomScale, at = middle, whole = first || scale <= fitted * 1.01
        if !first, let last, last.view != bounds.size || last.fit != drawn {
            if aim == nil {
                stood.removeAll { $0.view == last.view && $0.fit == last.fit }
                stood.append(last)
            } else if loose {
                // In the new window they are shown beside the card again, whatever was moved in the old one.
                left = (last, back)
                back = Place(spot: last, whole: whole)
                loose = false
            }
        }
        if let left, left.spot.view == bounds.size, left.spot.fit == drawn {
            (back, loose) = (left.back, true)
        }
        minimumZoomScale = 0.01
        maximumZoomScale = 10
        zoomScale = 1
        sheet.frame = CGRect(origin: .zero, size: size)
        contentSize = size
        if first {
            kept = camera?.start
            camera?.start = nil
        }
        fitted = fitScale
        slack = .zero
        if first, kept == nil, aim != nil, back == nil {
            back = Place(spot: CastCamera.Spot(scale: fitScale, origin: .zero, view: bounds.size, fit: drawn), whole: true)
        }
        let most = max(Self.nearest, fitScale * 2)
        if kept == nil, !flying, let target {
            maximumZoomScale = most
            return put(target)
        }
        let before = kept ?? (loose ? left?.spot : aim == nil ? stood.last { $0.view == bounds.size && $0.fit == drawn } : nil)
        if let before, before.view == bounds.size, before.fit == drawn {
            maximumZoomScale = most
            return put(MapSight(scale: Double(before.scale), origin: MapShape.Point(x: Double(before.origin.x), y: Double(before.origin.y))))
        }
        zoomScale = before.map { min(max($0.scale, fitScale), most) } ?? (whole ? fitScale : min(max(scale, fitScale), most))
        minimumZoomScale = fitScale
        maximumZoomScale = most
        contentInset = insets(zoomScale)
        if let before {
            contentOffset = offset(of: before)
        } else if whole {
            // All of it, also what the card lies over: moved aside for that, somebody would be off the screen.
            contentOffset = CGPoint(x: (size.width * zoomScale - bounds.width) / 2, y: (size.height * zoomScale - bounds.height) / 2)
        } else {
            contentOffset = offset(centring: on(at), at: zoomScale)
        }
        // The keyboard went away while it flew to somebody found: it still goes there.
        if let heading { go(to: heading.scale, centring: on(heading.centre), slowly: true) }
    }

    /// The window changes under a flight: where to is kept for the new one. To the whole map: whatever its zoom is there.
    private func interrupt() {
        guard let to = glide?.to else { return }
        // Looking at somebody, that is worked out anew.
        guard aim == nil || loose else { return stopGlide() }
        heading = (to.0 <= fitted * 1.01 ? 0 : to.0, drawn.undo(MapShape.Point(x: Double(to.1.x), y: Double(to.1.y))))
        stopGlide()
    }

    /// A place of the map as it is laid out, on the map as this window shows it.
    private func on(_ p: MapShape.Point) -> CGPoint { let p = drawn.of(p); return CGPoint(x: p.x, y: p.y) }
    private static let nearest: CGFloat = 3.2

    /// To the point where it was left; in a window of another size, with the same thing in the middle.
    private func offset(of spot: CastCamera.Spot) -> CGPoint {
        if spot.view == bounds.size, spot.fit == drawn { return CGPoint(x: -spot.origin.x, y: -spot.origin.y) }
        return offset(centring: CastMapReturn.Spot(spot).middle.map(on) ?? CGPoint(x: size.width / 2, y: size.height / 2), at: zoomScale)
    }

    /// Centres a map smaller than the screen; more room where the card is, so that all of it can be moved clear.
    private func insets(_ scale: CGFloat) -> UIEdgeInsets {
        let h = max(0, (bounds.width - size.width * scale) / 2), v = max(0, (bounds.height - size.height * scale) / 2)
        return UIEdgeInsets(top: v + slack.top, left: h + slack.left, bottom: v + covered.bottom + slack.bottom, right: h + covered.right + slack.right)
    }

    private var clear: CGPoint { CGPoint(x: (bounds.width - covered.right) / 2, y: (bounds.height - covered.bottom) / 2) }

    /// The offset that puts a point of the map in the middle of what isn't covered, within the map.
    private func offset(centring p: CGPoint, at scale: CGFloat) -> CGPoint {
        let inset = insets(scale)
        let x = p.x * scale - clear.x, y = p.y * scale - clear.y
        let right = max(size.width * scale + inset.right - bounds.width, -inset.left)
        let bottom = max(size.height * scale + inset.bottom - bounds.height, -inset.top)
        return CGPoint(x: min(max(x, -inset.left), right), y: min(max(y, -inset.top), bottom))
    }

    private var centre: CGPoint { CGPoint(x: (contentOffset.x + clear.x) / zoomScale, y: (contentOffset.y + clear.y) / zoomScale) }

    func fit() {
        taken()
        back = nil
        go(to: fitScale, centring: CGPoint(x: size.width / 2, y: size.height / 2))
    }
    func zoom(by factor: CGFloat) {
        guard factor > 1 || zoomScale > fitScale * 1.001 else { return }
        let at = centre
        taken()
        go(to: zoomScale * factor, centring: at)
    }
    /// To somebody who is being chosen: from near enough to read the names around them, and with theirs.
    func find(_ p: MapShape.Point, chosen: Bool) {
        if back == nil || loose { back = here }
        loose = false
        found = (p, !chosen)
        go(to: max(zoomScale, 1.1), centring: on(p), slowly: true)
    }
    func fly(to r: MapShape.Rect) {
        taken()
        back = nil
        let r = drawn.of(r).cgRect
        let room = CGSize(width: bounds.width - covered.right - 24, height: bounds.height - covered.bottom - 24)
        go(to: min(room.width / r.width, room.height / r.height, 1.6), centring: CGPoint(x: r.midX, y: r.midY), slowly: true)
    }

    private func go(to wanted: CGFloat, centring p: CGPoint, slowly: Bool = false, asked: Bool = true) {
        guard size.width > 0, bounds.width > 0 else { return }
        stopGlide()
        heading = nil
        kept = nil
        slack = .zero
        if asked { stood = [] }
        start(min(max(wanted, fitScale), maximumZoomScale), p, slowly: slowly)
    }

    /// To exactly there, also further out than the whole map, or beyond its edge.
    private func go(to sight: MapSight) {
        guard size.width > 0, bounds.width > 0 else { return }
        stopGlide()
        heading = nil
        kept = nil
        let scale = min(CGFloat(sight.scale), maximumZoomScale)
        slack = room(for: sight)
        start(scale, CGPoint(x: (clear.x - CGFloat(sight.origin.x)) / scale, y: (clear.y - CGFloat(sight.origin.y)) / scale), slowly: false)
    }

    /// The same without a flight, for a window that is just being laid out.
    private func put(_ sight: MapSight) {
        zoomScale = min(CGFloat(sight.scale), maximumZoomScale)
        minimumZoomScale = min(fitScale, zoomScale)
        place(sight)
    }

    private func place(_ sight: MapSight) {
        slack = room(for: sight)
        contentInset = insets(zoomScale)
        contentOffset = CGPoint(x: -CGFloat(sight.origin.x), y: -CGFloat(sight.origin.y))
    }

    /// What it takes for the map to stand there, beyond where it could be moved to.
    private func room(for sight: MapSight) -> UIEdgeInsets {
        slack = .zero
        let scale = min(CGFloat(sight.scale), maximumZoomScale), inset = insets(scale), x = -CGFloat(sight.origin.x), y = -CGFloat(sight.origin.y)
        return UIEdgeInsets(top: max(0, -inset.top - y), left: max(0, -inset.left - x),
                            bottom: max(0, y - (size.height * scale + inset.bottom - bounds.height)), right: max(0, x - (size.width * scale + inset.right - bounds.width)))
    }

    private func start(_ scale: CGFloat, _ p: CGPoint, slowly: Bool) {
        minimumZoomScale = min(fitScale, zoomScale, scale)
        // As near to there as the map may be moved.
        let at = offset(centring: p, at: scale), pivot = clear
        let p = CGPoint(x: (at.x + pivot.x) / scale, y: (at.y + pivot.y) / scale)
        if still {
            move(scale, p, pivot)
            minimumZoomScale = min(fitScale, scale)
            return
        }
        pace = slowly ? 0.45 : 0.32
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        glide = (link, CACurrentMediaTime(), pivot, (zoomScale, centre), (scale, p))
        // What the way there takes, not yet what the end of it does.
        place(MapSight(scale: Double(zoomScale), origin: MapShape.Point(x: Double(-contentOffset.x), y: Double(-contentOffset.y))))
    }
    private var pace = 0.32

    private func move(_ scale: CGFloat, _ p: CGPoint, _ pivot: CGPoint) {
        zoomScale = scale
        place(MapSight(scale: Double(scale), origin: MapShape.Point(x: Double(pivot.x - p.x * scale), y: Double(pivot.y - p.y * scale))))
        report()
    }

    @objc private func step() {
        guard let glide else { return }
        let t = min(CGFloat((CACurrentMediaTime() - glide.start) / pace), 1)
        let e = 1 - (1 - t) * (1 - t) * (1 - t)
        let (from, to) = (glide.from, glide.to)
        let growth: CGFloat = pow(to.0 / from.0, e)
        let x = from.1.x + (to.1.x - from.1.x) * e, y = from.1.y + (to.1.y - from.1.y) * e
        move(from.0 * growth, CGPoint(x: x, y: y), glide.pivot)
        if t >= 1 {
            stopGlide()
            minimumZoomScale = min(fitScale, to.0)
        }
    }

    private func stopGlide() {
        glide?.link.invalidate()
        glide = nil
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        // A step was opened over it while it glided: it arrives at once, so that Back finds it there.
        if newWindow == nil, let way = glide {
            stopGlide()
            move(way.to.0, way.to.1, way.pivot)
            minimumZoomScale = min(fitScale, way.to.0)
        }
    }

    // MARK: Touches

    /// A drag that starts on the map moves the map: whatever would drag the sheet has to wait for it.
    func gestureRecognizer(_ mine: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard mine === panGestureRecognizer, other is UIPanGestureRecognizer, !(other is UIScreenEdgePanGestureRecognizer), let owner = other.view else { return false }
        return !owner.isDescendant(of: self)
    }

    @objc private func tap(_ recognizer: UITapGestureRecognizer) {
        let p = recognizer.location(in: self)
        later?.cancel()
        switch tapped?(CGPoint(x: p.x - contentOffset.x, y: p.y - contentOffset.y)) {
        case .now(let act)?: act()
        case .later(let act)?:
            // The first tap of a double tap must not put the card away.
            let work = DispatchWorkItem(block: act)
            later = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        case nil: break
        }
    }

    @objc private func doubleTap(_ recognizer: UITapGestureRecognizer) {
        later?.cancel()
        let near = max(1.2, fitScale * 1.8), at = recognizer.location(in: sheet)
        if zoomScale < near - 0.05 {
            taken()
            go(to: near, centring: at)
        } else {
            fit()
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { sheet }
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { taken() }
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { taken() }
    /// A hand has it now.
    private func taken() {
        stopGlide()
        heading = nil
        kept = nil
        stood = []
        left = nil
        found = nil
        if aim != nil { loose = true }
        check?.cancel()
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { if !arranging { report() } }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        contentInset = insets(zoomScale)
        if !arranging { report() }
    }

    private func report() {
        guard let camera, laidOut != .zero else { return }
        // Between a new window and its layout nothing on the screen is meant.
        guard laidOut == bounds.size, !refitted else { return }
        let origin = CGPoint(x: -contentOffset.x, y: -contentOffset.y), at = centre
        middle = drawn.undo(MapShape.Point(x: Double(at.x), y: Double(at.y)))
        if camera.scale != zoomScale { camera.scale = zoomScale }
        if camera.origin != origin { camera.origin = origin }
        let spot = CastCamera.Spot(scale: zoomScale, origin: origin, view: bounds.size, fit: drawn)
        last = spot
        rest?.cancel()
        guard camera.settled != spot else { return }
        let work = DispatchWorkItem { [weak camera] in camera?.settled = spot }
        rest = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    // MARK: Holding somebody

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let held = held?(CGPoint(x: location.x - contentOffset.x, y: location.y - contentOffset.y)) else { return nil }
        later?.cancel()
        lifted = held
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in held.menu.menu(held.name) }
    }
    private var lifted: Held?

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        preview()
    }
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        preview()
    }

    /// Their name, not the whole map, comes up.
    private func preview() -> UITargetedPreview? {
        guard let lifted, window != nil else { return nil }
        let label = UILabel()
        label.text = lifted.name
        label.font = .preferredFont(forTextStyle: .headline)
        label.textAlignment = .center
        label.sizeToFit()
        label.frame = CGRect(x: 0, y: 0, width: label.bounds.width + 28, height: label.bounds.height + 18)
        label.backgroundColor = .secondarySystemBackground
        let look = UIPreviewParameters()
        look.visiblePath = UIBezierPath(roundedRect: label.bounds, cornerRadius: label.bounds.height / 2)
        return UITargetedPreview(view: label, parameters: look,
                                 target: UIPreviewTarget(container: self, center: CGPoint(x: lifted.at.x + contentOffset.x, y: lifted.at.y + contentOffset.y)))
    }
}

// MARK: What holding a person offers

/// The same few ways on wherever somebody is held: in People, on the map, in a close-up.
struct MapMenu {
    struct Item { var title: String; var icon: String; var go: () -> Void }
    var items: [Item]

    @MainActor func menu(_ name: String) -> UIMenu {
        UIMenu(title: name, children: items.map { item in UIAction(title: item.title, image: UIImage(systemName: item.icon)) { _ in item.go() } })
    }
}

/// In a SwiftUI menu.
struct MapMenuItems: View {
    let menu: MapMenu
    var body: some View {
        ForEach(Array(menu.items.enumerated()), id: \.offset) { _, item in
            Button(action: item.go) { Label(item.title, systemImage: item.icon) }
        }
    }
}

// MARK: Dragging on a page of the map

extension View {
    /// Takes drags up and down for itself, so that the sheet isn't pulled by something that looks like
    /// a map or a card. `moved` and `ended`: how far, and how fast at the end. `begins`: whether this one,
    /// down or up, is taken; what scrolls inside has the others.
    func mapDrag(begins: ((_ down: Bool) -> Bool)? = nil, moved: @escaping (CGFloat) -> Void = { _ in }, ended: @escaping (CGFloat, CGFloat) -> Void = { _, _ in }) -> some View {
        modifier(MapDrag(begins: begins, moved: moved, ended: ended))
    }

    /// A card over the map goes away with a drag down, and is back where it was after a short one. The map
    /// stays. `beside`: at the side its text scrolls, and only from its top is the card pulled.
    func cardPull(beside: Bool, close: (() -> Void)?) -> some View { modifier(CardPull(beside: beside, close: close)) }
}

private struct CardPull: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let beside: Bool
    let close: (() -> Void)?
    @State private var pulled: CGFloat = 0
    @State private var atTop = true

    func body(content: Content) -> some View {
        reporting(content)
            .offset(y: pulled)
            .mapDrag(begins: beside ? { down in down && atTop } : nil, moved: { if close != nil { pulled = max(0, $0) } }, ended: { way, more in
                guard let close, way + more > 70, way > 12 else {
                    withAnimation(reduceMotion ? nil : .snappy) { pulled = 0 }
                    return
                }
                guard beside, !reduceMotion else { return close() }
                // The way it was pulled, not out at the side as after its button.
                withAnimation(.easeIn(duration: 0.2)) { pulled = 1600 } completion: { close() }
            })
            .accessibilityAction(.escape) { close?() }
    }

    @ViewBuilder private func reporting(_ content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y <= 1 - $0.contentInsets.top } action: { _, now in atTop = now }
        } else {
            content
        }
    }
}

/// Behind a drawn map: no drag on that pulls the sheet. A list over it is let go of: at its top a drag down
/// closes the sheet, as anywhere, and further down it scrolls.
struct SheetHold: UIViewRepresentable {
    func makeUIView(context: Context) -> Holder { Holder() }
    func updateUIView(_ view: Holder, context: Context) {}
    static func dismantleUIView(_ view: Holder, coordinator: ()) { view.letGo() }

    final class Holder: UIView, UIGestureRecognizerDelegate {
        private let pan = UIPanGestureRecognizer()

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            pan.delegate = self
            pan.cancelsTouchesInView = false
            pan.delaysTouchesEnded = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            letGo()
            guard window != nil else { return }
            // The page's own view: the bar is not in it.
            var above: UIView? = superview
            while let view = above, !(view.next is UIViewController) { above = view.superview }
            above?.addGestureRecognizer(pan)
        }

        func letGo() { pan.view?.removeGestureRecognizer(pan) }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard bounds.contains(touch.location(in: self)) else { return false }
            var under = touch.view
            while let view = under, view !== pan.view {
                if view is UIScrollView { return view is CastScrollView }
                under = view.superview
            }
            return true
        }

        /// Sideways is the way back.
        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === pan else { return super.gestureRecognizerShouldBegin(g) }
            let speed = pan.velocity(in: pan.view)
            return abs(speed.y) > abs(speed.x)
        }

        /// What drags something further out: the sheet.
        private func isOutside(_ other: UIGestureRecognizer) -> Bool {
            guard other is UIPanGestureRecognizer, !(other is UIScreenEdgePanGestureRecognizer), let page = pan.view, let owner = other.view else { return false }
            return owner !== page && page.isDescendant(of: owner)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { isOutside(other) }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { !isOutside(other) }
    }
}

private struct MapDrag: ViewModifier {
    let begins: ((Bool) -> Bool)?
    let moved: (CGFloat) -> Void
    let ended: (CGFloat, CGFloat) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.gesture(OwnPan(begins: begins, moved: moved, ended: ended))
        } else if begins != nil {
            // Before iOS 18 a drag of its own would keep the text from scrolling: there is the button.
            content
        } else {
            content.gesture(DragGesture(minimumDistance: 10).onChanged { moved($0.translation.height) }
                .onEnded { ended($0.translation.height, $0.predictedEndTranslation.height - $0.translation.height) })
        }
    }
}

@available(iOS 18, *)
private struct OwnPan: UIGestureRecognizerRepresentable {
    let begins: ((Bool) -> Bool)?
    let moved: (CGFloat) -> Void
    let ended: (CGFloat, CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var begins: ((Bool) -> Bool)?
        /// Sideways is the way back.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let speed = pan.velocity(in: pan.view)
            return abs(speed.y) > abs(speed.x) && begins?(speed.y > 0) ?? true
        }
        func gestureRecognizer(_ mine: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        context.coordinator.begins = begins
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) { context.coordinator.begins = begins }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let way = recognizer.translation(in: recognizer.view).y
        switch recognizer.state {
        case .changed: moved(way)
        case .ended: ended(way, recognizer.velocity(in: recognizer.view).y * 0.2)
        case .cancelled, .failed: ended(0, 0)
        default: break
        }
    }
}

extension RelationKind {
    var color: Color {
        switch self {
        case .family: return .blue
        case .romance: return .pink
        case .ally: return .green
        case .mentor: return .teal
        case .worksFor: return .indigo
        case .rival: return .orange
        case .enemy: return .red
        case .other: return .secondary
        }
    }
}
