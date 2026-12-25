import SwiftUI
import UIKit

// The drawing of many people at once, and the scroll view it moves in: used by Everyone on the Cast
// Map. It draws at the zoom it is seen at, so names stay sharp.

/// One finished layout, with what it was made for.
struct CastDrawing {
    var cast: Cast
    var names: [[String]]
    var placement: CastMapLayout.Placement
    /// Each person's group, for its colour, and the groups' names where they have room.
    var group: [Int?]
    var labels: [(name: String, group: Int, rect: MapShape.Rect)] = []
}

// MARK: Drawing

enum CastDrawingStyle {
    static let fontSize: CGFloat = 13
    static let lineHeight: CGFloat = 16
    static let labelSize: CGFloat = 11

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

    /// The room a group's name takes over its people.
    static func labelSize(_ name: String) -> MapShape.Size {
        let font = UIFont.systemFont(ofSize: labelSize, weight: .semibold)
        return MapShape.Size(width: Double((name as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 4), height: Double(labelSize) + 3)
    }

    /// The colour of a group, the same wherever it is seen. Steps of the golden angle: neighbours in
    /// the list are far apart in colour, however many groups there are.
    static func shade(_ group: Int) -> Color {
        Color(hue: (0.08 + Double(group) * 0.381966).truncatingRemainder(dividingBy: 1), saturation: 0.55, brightness: 0.75)
    }
}

/// Draws at the camera's zoom rather than being scaled by it, so names stay sharp.
struct CastCanvas: View {
    let drawing: CastDrawing
    let camera: CastCamera
    let picked: Set<RelationKind>
    let selected: String?
    let card: Color?
    let surface: Color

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
            // Over the lines, so they can be read; every name is clear of them.
            for label in drawing.labels {
                let rect = label.rect.cgRect
                context.fill(Capsule().path(in: rect), with: .color(surface))
                context.draw(Text(label.name).font(.system(size: CastDrawingStyle.labelSize, weight: .semibold)).foregroundColor(.secondary),
                             at: CGPoint(x: rect.midX, y: rect.midY))
            }
            for (i, person) in people.enumerated() {
                let rect = drawing.placement.names[i].cgRect
                guard rect.intersects(seen) else { continue }
                let shape = RoundedRectangle(cornerRadius: person.isGroup ? 5 : 12, style: .continuous).path(in: rect)
                let lit = bright.contains(i)
                context.fill(shape, with: .color(base))
                if let group = drawing.group[i] {
                    context.fill(shape, with: .color(CastDrawingStyle.shade(group).opacity(lit ? 0.32 : 0.1)))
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

extension MapShape.Rect {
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
struct CastScroll: UIViewRepresentable {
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

final class CastScrollView: UIScrollView, UIScrollViewDelegate {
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
    private var readable: CGFloat { min(max(UIFontMetrics.default.scaledValue(for: 100) / 100, 1), 1.8) }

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
