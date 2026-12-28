import SwiftUI
import UIKit
import Observation

/// Presents the chapter reader and the book reader full screen when the app model asks for them
/// (`readerRequest`, `bookRequest`), whichever tab or sheet asked, as Aidoku presents its reader:
/// a UIKit full-screen presentation that from iOS 18 zooms out of the cover it was opened from
/// and closes with the system's swipe down.
///
/// The request is the single source of truth. Setting it presents the reader; clearing it (the
/// reader's close button) dismisses it; a dismissal by the system's swipe down clears it. A new
/// request while a reader is open closes that one and opens the new one.
@MainActor
final class ReaderPresenter {
    enum Kind { case chapter, book }

    private let app: AppModel
    private weak var root: UIViewController?
    /// The Library grid's UIKit cover for a novel or book id, when the grid is on screen.
    private let libraryCover: (Kind, String) -> UIView?
    private var shown: [Kind: ReaderHostingController] = [:]
    private var retries: [Kind: Int] = [:]

    init(app: AppModel, root: UIViewController, libraryCover: @escaping (Kind, String) -> UIView?) {
        self.app = app
        self.root = root
        self.libraryCover = libraryCover
        track()
        // A request made before the shell was up.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.sync(.chapter)
                self?.sync(.book)
            }
        }
    }

    private func track() {
        withObservationTracking {
            _ = app.readerRequest
            _ = app.bookRequest
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.sync(.chapter)
                    self.sync(.book)
                    self.track()
                }
            }
        }
    }

    private func requestId(_ kind: Kind) -> String? {
        switch kind {
        case .chapter: return app.readerRequest?.id
        case .book: return app.bookRequest?.id
        }
    }

    /// Brings what is on screen in line with the request.
    private func sync(_ kind: Kind) {
        let wanted = requestId(kind)
        // One UIKit refused to present, or one already gone: forget it.
        if let current = shown[kind], current.presentingViewController == nil, !current.isBeingPresented, !current.isBeingDismissed {
            shown[kind] = nil
        }
        if let current = shown[kind] {
            guard current.requestId != wanted else { return }
            // Still opening: UIKit ignores a dismissal now, so close it once it is up.
            if current.isBeingPresented {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    MainActor.assumeIsolated { self?.sync(kind) }
                }
                return
            }
            // Closed by the request (the close button, or a new request): the system animates it,
            // and its disappearance (see ReaderHostingController) opens any new one.
            if !current.isBeingDismissed, let presenter = current.presentingViewController {
                // Something over it (a book over a chapter) goes with it, and the reader under it never
                // disappears again: what closing it does is done now (once; see `gone`).
                if current.presentedViewController != nil { ReaderHostingController.gone(current.requestId) }
                presenter.dismiss(animated: true)
            }
            return
        }
        guard wanted != nil else { return }
        present(kind)
    }

    private func present(_ kind: Kind) {
        guard let root else { return }
        // Above whatever is showing (a sheet, the Library's search). While something is still
        // coming or going, UIKit can't present: try again shortly.
        var top = root
        var busy = false
        while let next = top.presentedViewController {
            if next.isBeingDismissed || next.isBeingPresented { busy = true; break }
            top = next
        }
        if busy {
            let tries = retries[kind, default: 0]
            guard tries < 40 else {
                // Still blocked after four seconds: drop the request rather than open it late.
                retries[kind] = 0
                clear(kind)
                return
            }
            retries[kind] = tries + 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                MainActor.assumeIsolated { self?.sync(kind) }
            }
            return
        }
        retries[kind] = 0
        guard let controller = makeReader(kind) else { return }
        shown[kind] = controller
        top.present(controller, animated: true)
    }

    private func makeReader(_ kind: Kind) -> ReaderHostingController? {
        let content: AnyView
        let id: String
        let source: String?
        let item: String
        switch kind {
        case .chapter:
            guard let request = app.readerRequest else { return nil }
            content = AnyView(ReaderScreen(app: app, request: request).modifier(HostedAppStyle(app: app)))
            id = request.id
            source = request.zoomSource
            item = request.novelId
        case .book:
            guard let request = app.bookRequest else { return nil }
            content = AnyView(BookReaderView(request: request).modifier(HostedAppStyle(app: app)))
            id = request.id
            source = request.zoomSource
            item = request.book.id
        }
        let controller = ReaderHostingController(requestId: id, rootView: content)
        controller.modalPresentationStyle = .fullScreen
        // Sepia and Light read light, Dark and Black dark, System follows the app.
        controller.style = { [weak app = self.app] in
            guard let app, app.reader.theme != .system else { return .unspecified }
            return app.reader.palette(systemDark: false).isDark ? .dark : .light
        }
        controller.followStyle()
        if #available(iOS 18.0, *) {
            // Out of the cover that opened it: a SwiftUI screen's marked cover, else the Library
            // grid's cell; with neither on screen the system's fallback. Asked again on closing.
            let options = UIViewController.Transition.ZoomOptions()
            options.interactiveDismissShouldBegin = { [weak controller] drag in
                // Not under a panel that leaves the page live behind it.
                guard let controller, controller.presentedViewController == nil, !controller.isPulled else { return false }
                let begins = ReaderSwipeClose.begins(willBegin: drag.willBegin, at: drag.location, velocity: drag.velocity, barBottom: controller.barBottom)
                PerfProbe.shared.record("close.asked", begins ? 1 : 0)
                return begins
            }
            controller.close = { [weak self] in
                guard let self, self.requestId(kind) == id else { return }
                self.clear(kind)
            }
            controller.preferredTransition = .zoom(options: options) { [weak self] _ in
                ReaderZoomSources.shared.view(for: source) ?? self?.libraryCover(kind, item)
            }
        }
        controller.onClosed = { [weak self, weak controller] in
            guard let self else { return }
            if let controller, self.shown[kind] === controller { self.shown[kind] = nil }
            // A newer reader of this kind is already up.
            guard self.shown[kind] == nil else { return }
            // A swipe down closed it: clear the request, as the close button does. A different
            // request is a new reader waiting to open.
            if self.requestId(kind) == id { self.clear(kind) } else { self.sync(kind) }
        }
        return controller
    }

    private func clear(_ kind: Kind) {
        switch kind {
        case .chapter: app.readerRequest = nil
        case .book: app.bookRequest = nil
        }
    }
}

/// Dragging a chapter or a book down closes it, bars or not. The system's zoom moves the page with
/// the finger and springs back when it is let go of early; here only whether a drag is meant so.
/// Where the system doesn't come to it, ReaderDrag does the same.
@MainActor
enum ReaderSwipeClose {
    /// What else a drag down on the page would be.
    enum Owner {
        case nobody
        /// Words are selected: the drag is theirs, as it is no page turn then either.
        case words
        /// The top of a section with one before it, in scrolling mode: pulling brings that one.
        case earlierText
    }

    static var barsShown = true
    /// The pages on show, among all that a reader has on the screen.
    static let pages = NSHashTable<UIView>.weakObjects()
    /// Asked of the page on show.
    static var owner: () -> Owner = { .nobody }
    /// The last touch on the reader was a mouse's or a trackpad's.
    static var pointer = false
    /// And what it came down on.
    static var under = PageClose.Under.other

    /// `willBegin`: the system's own view.
    static func begins(willBegin: Bool, at point: CGPoint, velocity: CGVector, barBottom: CGFloat) -> Bool {
        // The bar scrolls nothing.
        PageClose.begins(dx: velocity.dx, dy: velocity.dy, onBar: barsShown && point.y < barBottom, pointer: pointer,
                         under: under, system: willBegin, free: owner() == .nobody)
    }
}

/// A reader's hosting controller, which reports when it has gone, however it was closed.
final class ReaderHostingController: UIHostingController<AnyView> {
    let requestId: String
    var onClosed: (() -> Void)?
    /// Closes it as the system's drag does, for a drag that the system left (see ReaderDrag).
    /// Nil before iOS 18, where it closes with its button.
    var close: (() -> Void)?
    /// How often it has set off, also under the finger; it may have sprung back.
    private(set) var departures = 0
    /// Whether a drag may close it: nothing is over it.
    var isBare: Bool { close != nil && presentedViewController == nil && presentingViewController != nil }
    /// Neither coming nor going, nor on its way back from having been let go of.
    var isAtRest: Bool { !isBeingPresented && !isBeingDismissed }

    var barBottom: CGFloat { (view.window?.safeAreaInsets.top ?? 0) + 60 }

    // MARK: Pulled down by ReaderDrag

    /// The page's outline while it is out of its place. What it shows moves inside the view, whose own frame
    /// is left alone: it is the system's zoom that closes it from there.
    private var card: CAShapeLayer?
    var isPulled: Bool { card != nil }
    private static let corner: CGFloat = 36
    /// Tells a way back that was overtaken by another pull.
    private var pulls = 0

    private func outline(_ pull: PagePull, corner: CGFloat) -> CGPath {
        let size = view.bounds.size, w = size.width * pull.scale, h = size.height * pull.scale
        return CGPath(roundedRect: CGRect(x: size.width / 2 + pull.x - w / 2, y: size.height / 2 + pull.y - h / 2, width: w, height: h),
                      cornerWidth: corner, cornerHeight: corner, transform: nil)
    }

    /// `from`: where the finger was when the page began to follow it, in the window.
    func pull(by way: CGVector, from point: CGPoint) {
        let at = view.convert(point, from: nil), size = view.bounds.size
        guard size.width > Self.corner * 4, size.height > Self.corner * 4 else { return }
        let pull = PagePull(dx: way.dx, dy: way.dy, atX: at.x, atY: at.y, width: size.width, height: size.height)
        let card = self.card ?? CAShapeLayer()
        pulls += 1
        self.card = card
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.removeAllAnimations()
        view.layer.removeAnimation(forKey: Self.back)
        card.path = outline(pull, corner: Self.corner)
        view.layer.mask = card
        view.layer.sublayerTransform = CATransform3DMakeAffineTransform(CGAffineTransform(a: pull.scale, b: 0, c: 0, d: pull.scale, tx: pull.x, ty: pull.y))
        CATransaction.commit()
    }

    private static let back = "reader.back"

    /// Back to its place; also while it closes, when the zoom has the view and this fills it again.
    func letGo() {
        guard let card else { return }
        func spring(_ key: String, from: Any?, to: Any?) -> CASpringAnimation {
            let made = CASpringAnimation(keyPath: key)
            made.stiffness = 320
            made.damping = 34
            made.fromValue = from
            made.toValue = to
            made.duration = made.settlingDuration
            return made
        }
        let whole = outline(PagePull(dx: 0, dy: 0, atX: 0, atY: 0, width: 0, height: 0), corner: 0.5)
        let shown = view.layer.sublayerTransform
        pulls += 1
        let mine = pulls
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.pulls == mine else { return }
                self.view.layer.mask = nil
                self.card = nil
            }
        }
        card.add(spring("path", from: card.path, to: whole), forKey: Self.back)
        view.layer.add(spring("sublayerTransform", from: NSValue(caTransform3D: shown), to: NSValue(caTransform3D: CATransform3DIdentity)), forKey: Self.back)
        card.path = whole
        view.layer.sublayerTransform = CATransform3DIdentity
        CATransaction.commit()
    }

    private static var goneWork: [String: () -> Void] = [:]
    /// What a screen does when its reader is closed, registered by the screen.
    static func whenGone(_ id: String, _ work: @escaping () -> Void) { goneWork[id] = work }
    /// Runs it, once, whichever way the reader was closed: its button, a swipe down, the whole stack
    /// dismissed from below, or a new request while it was covered.
    static func gone(_ id: String) { goneWork.removeValue(forKey: id)?() }

    private struct Weak { weak var controller: ReaderHostingController? }
    private static var made: [Weak] = []

    /// Whether the reader for a request is still open: a full-screen cover over it (the Cast Map)
    /// takes it off the screen just as closing it does, and it comes back.
    static func isOpen(_ id: String) -> Bool {
        made.contains { $0.controller.map { $0.requestId == id && $0.presentingViewController != nil && !$0.isBeingDismissed } ?? false }
    }
    /// Light or dark from the reader's theme. Hosted by UIKit, the screen's own
    /// `.preferredColorScheme` no longer reaches what it presents, so popovers, sheets, the
    /// card over the page and the keyboard went dark over a sepia page in a dark app.
    var style: (() -> UIUserInterfaceStyle)?

    /// Applies the style, and again whenever the reader's theme changes.
    func followStyle() {
        guard let style else { return }
        withObservationTracking {
            overrideUserInterfaceStyle = style()
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.followStyle() } }
        }
    }

    init(requestId: String, rootView: AnyView) {
        self.requestId = requestId
        super.init(rootView: rootView)
        Self.made = Self.made.filter { $0.controller != nil } + [Weak(controller: self)]
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        // The probe for UI tests: the full-screen reader covers the one on the app's root.
        PerfProbeView.install(in: view)
        view.addGestureRecognizer(ReaderDrag(reader: self))
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        departures += 1
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Gone for good (not just covered by something it presented): the close button's dismiss,
        // or the system's swipe down, which a cancelled swipe never reaches.
        guard isBeingDismissed || presentingViewController == nil else { return }
        Self.gone(requestId)
        let closed = onClosed
        onClosed = nil
        closed?()
    }
}
