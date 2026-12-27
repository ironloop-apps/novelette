import UIKit
import WebKit

/// Curl for books that follows the finger, as in Apple Books.
///
/// A web page can't curl, so the curl runs over pictures of pages: this page, the next
/// and the previous one, made ahead of time while nothing moves. UIKit's own page curl
/// shows them, and its drag is attached to the web view (`gestureRecognizers` may be moved
/// to another view to choose where the curl can be grabbed), so the page curls under the
/// finger from the first touch. The pictures stay hidden until a curl starts; when it
/// lands, the live page moves on underneath and the pictures go.
@MainActor
final class BookCurl: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    private weak var web: WKWebView?
    /// The drag recognizers moved onto the web view.
    private var drags: [UIGestureRecognizer] = []
    private let pager = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
    var rightToLeft = false
    /// The page colour behind a picture.
    var background: () -> UIColor = { .systemBackground }
    /// Moves the live page on by one and reports the new place; false at a section edge.
    var step: (Int) async -> Bool = { _ in false }
    /// Past the first or last page of a section: the neighbouring section loads.
    var boundary: (Int) -> Void = { _ in }
    /// A turn began, by drag or tap. It may still be let go of.
    var began: () -> Void = {}
    /// The turn happened; called before the live page moves.
    var turned: () -> Void = {}
    /// The curl is over and the live page is in place.
    var landed: () -> Void = {}
    /// The edge a drag is pulling at.
    private var edgePull = 0

    private var current: UIImage?
    private var next: UIImage?
    private var previous: UIImage?
    private var nextIsEdge = false
    private var previousIsEdge = false
    /// The place and size the pictures were made for.
    private var preparedFor: (page: Int, count: Int, size: CGSize)?
    private var lastPlace: (page: Int, count: Int)?
    private var preparing = false
    private(set) var turning = false
    private var pendingStep = 0
    private var refreshScheduled = false

    /// A finger that goes down curls nothing: it closes the book.
    private var gates: [CurlGate] = []

    init(web: WKWebView, gestures: Bool) {
        self.web = web
        super.init()
        pager.isDoubleSided = false
        pager.dataSource = self
        pager.delegate = self
        pager.view.isHidden = true
        // The pictures never take touches; the drag lives on the web view.
        pager.view.isUserInteractionEnabled = false
        for g in pager.gestureRecognizers {
            if g is UITapGestureRecognizer || !gestures { g.isEnabled = false; continue }
            g.addTarget(self, action: #selector(dragged(_:)))
            web.addGestureRecognizer(g)
            if let pan = g as? UIPanGestureRecognizer { gates.append(CurlGate(before: pan)) }
            drags.append(g)
        }
    }

    /// The pager's own drag recognizers are switched off while text is selected, so dragging
    /// a selection handle can't curl the page.
    func setSelectionActive(_ on: Bool) {
        for g in drags { g.isEnabled = !on }
    }

    // MARK: Pictures

    /// The page reported where it is now (after loading, a turn, or any other move).
    func noted(page: Int, count: Int) {
        lastPlace = (page, count)
        scheduleRefresh()
    }

    /// The page changed in a way its number doesn't show (theme, font, a jump): make new pictures.
    func invalidate() {
        preparedFor = nil
        current = nil; next = nil; previous = nil
        scheduleRefresh()
    }

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        // Let the page settle (fonts, a run of position reports) before taking pictures.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            Task { await self.refresh() }
        }
    }

    private func refresh() async {
        guard !preparing, !turning, let web, let place = lastPlace, web.window != nil else { return }
        let size = web.bounds.size
        if let p = preparedFor, p.page == place.page, p.count == place.count, p.size == size {
            // Same place: only fill in what a turn left missing.
            if current != nil, (next != nil || nextIsEdge), (previous != nil || previousIsEdge) { return }
        } else {
            current = nil; next = nil; previous = nil; nextIsEdge = false; previousIsEdge = false
        }
        await prepare(place: place, size: size)
    }

    private func prepare(place: (page: Int, count: Int), size: CGSize) async {
        guard let web, let host = web.superview else { return }
        preparing = true
        defer { preparing = false }
        install(in: host, over: web)
        if current == nil { current = try? await web.takeSnapshot(configuration: nil) }
        guard let current else { return }
        // A picture of this page covers the live one while it steps to its neighbours and back.
        // It sits beside the web view, not inside it, so it isn't in the pictures, and it takes
        // touches so nothing lands on a page that is only passing through.
        let cover = UIImageView(image: current)
        cover.frame = web.frame
        cover.backgroundColor = background()
        cover.isUserInteractionEnabled = true
        host.insertSubview(cover, aboveSubview: web)
        defer { cover.removeFromSuperview() }
        for dir in [1, -1] {
            if dir > 0, next != nil || nextIsEdge { continue }
            if dir < 0, previous != nil || previousIsEdge { continue }
            switch await BookPageStep.peek(dir, in: web) {
            case .moved: break
            case .edge:
                if dir > 0 { nextIsEdge = true } else { previousIsEdge = true }
                continue
            case .failed:
                // Cut off, perhaps after it had moved. Only the page itself says where its edges
                // are; the pictures are made again when it next reports its place.
                _ = await peekBack(in: web, count: place.count)
                preparedFor = nil
                return
            }
            let picture = try? await web.takeSnapshot(configuration: nil)
            // The page count changed under the pictures (fonts, a new size) or the page didn't
            // answer: they are of a layout that has gone. The page reports its new place itself.
            guard await peekBack(in: web, count: place.count) else { invalidate(); return }
            if dir > 0 { next = picture } else { previous = picture }
        }
        // Anything moved meanwhile (a turn, a jump): these pictures are for an old place.
        guard let now = lastPlace, now.page == place.page, now.count == place.count, web.bounds.size == size else {
            preparedFor = nil
            scheduleRefresh()
            return
        }
        preparedFor = (place.page, place.count, size)
        pager.setViewControllers([page(current, step: 0)], direction: .forward, animated: false)
    }

    /// Returns to the page the peek left, and says whether the page count is still `count`.
    private func peekBack(in web: WKWebView, count: Int) async -> Bool {
        (try? await web.callAsyncJavaScript(
            "const same = peekBack(count); await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))); return same;",
            arguments: ["count": count], in: nil, contentWorld: .page)) as? Bool ?? false
    }

    private func install(in host: UIView, over web: WKWebView) {
        pager.view.frame = web.frame
        if pager.view.superview !== host {
            pager.view.removeFromSuperview()
            host.insertSubview(pager.view, aboveSubview: web)
        } else {
            host.bringSubviewToFront(pager.view)
        }
    }

    private func page(_ image: UIImage, step: Int) -> UIViewController {
        let vc = SnapshotPage(image, background: background())
        vc.view.tag = step
        return vc
    }

    private var ready: Bool {
        guard let web, let p = preparedFor, current != nil else { return false }
        return p.size == web.bounds.size && !preparing
    }

    // MARK: Turning

    /// A tap turn, curled through; false when the pictures aren't ready (the caller curls the old way).
    func turn(_ dir: Int) -> Bool {
        guard ready, !turning else { return false }
        if dir > 0 ? nextIsEdge : previousIsEdge { turned(); boundary(dir); return true }
        guard let image = dir > 0 ? next : previous else { return false }
        began()
        turning = true
        pendingStep = dir
        pager.view.isHidden = false
        let forward = (dir > 0) != rightToLeft
        pager.setViewControllers([page(image, step: dir)], direction: forward ? .forward : .reverse, animated: true) { [weak self] _ in
            Task { await self?.land(dir) }
        }
        return true
    }

    /// A drag at a section's first or last page loads the neighbouring section once it is let go of
    /// far enough on; anywhere else UIKit's curl takes it (see `willTransitionTo`).
    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            edgePull = 0
            guard ready, !turning else { return }
            let dir = ((g.velocity(in: g.view).x < 0) != rightToLeft) ? 1 : -1
            if dir > 0 ? nextIsEdge : previousIsEdge { edgePull = dir; began() }
        case .ended:
            let dir = edgePull
            edgePull = 0
            guard dir != 0, !turning, let view = g.view,
                  PageTurn.commits(dx: g.translation(in: view).x, velocity: g.velocity(in: view).x, width: view.bounds.width,
                                   toLeft: (dir > 0) != rightToLeft) else { return }
            turned()
            boundary(dir)
        case .cancelled, .failed: edgePull = 0
        default: break
        }
    }

    func pageViewController(_ pvc: UIPageViewController, viewControllerAfter vc: UIViewController) -> UIViewController? {
        neighbour(forward: !rightToLeft)
    }

    func pageViewController(_ pvc: UIPageViewController, viewControllerBefore vc: UIViewController) -> UIViewController? {
        neighbour(forward: rightToLeft)
    }

    private func neighbour(forward: Bool) -> UIViewController? {
        guard ready, !turning else { return nil }
        if forward { return next.map { page($0, step: 1) } }
        return previous.map { page($0, step: -1) }
    }

    /// A drag started a curl: show the pictures, which look the same as the live page until it moves.
    func pageViewController(_ pvc: UIPageViewController, willTransitionTo pending: [UIViewController]) {
        pendingStep = pending.first?.view.tag ?? 0
        turning = true
        began()
        pager.view.isHidden = false
    }

    func pageViewController(_ pvc: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        guard completed, pendingStep != 0 else {
            turning = false
            pager.view.isHidden = true
            return
        }
        Task { await land(pendingStep) }
    }

    /// The curl landed: the live page moves on under the pictures, then they go.
    private func land(_ dir: Int) async {
        defer { turning = false; pendingStep = 0; landed() }
        turned()
        let moved = await step(dir)
        if moved {
            // Keep the pictures that are still right: the page left behind is the new neighbour.
            if dir > 0 { previous = current; current = next; next = nil; previousIsEdge = false; nextIsEdge = false }
            else { next = current; current = previous; previous = nil; nextIsEdge = false; previousIsEdge = false }
            if let p = preparedFor { preparedFor = (p.page + dir, p.count, p.size) }
            if let current { pager.setViewControllers([page(current, step: 0)], direction: .forward, animated: false) }
        } else {
            invalidate()
        }
        pager.view.isHidden = true
        scheduleRefresh()
    }
}
