import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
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
        controller.removeFindMenu = kind == .book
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
                guard let controller, controller.presentedViewController == nil else { return false }
                let bar = (controller.view.window?.safeAreaInsets.top ?? 0) + 60
                return ReaderSwipeClose.begins(willBegin: drag.willBegin, at: drag.location, velocity: drag.velocity, barBottom: bar)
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
    /// Asked of the page on show.
    static var owner: () -> Owner = { .nobody }
    /// The last touch on the reader was a mouse's or a trackpad's.
    fileprivate(set) static var pointer = false

    /// `willBegin`: the system's own view, which is no over text scrolled down from its top.
    static func begins(willBegin: Bool, at point: CGPoint, velocity: CGVector, barBottom: CGFloat) -> Bool {
        // The bar scrolls nothing.
        PageClose.begins(dx: velocity.dx, dy: velocity.dy, onBar: barsShown && point.y < barBottom, pointer: pointer,
                         free: willBegin && owner() == .nobody)
    }
}

/// Only looks at what touches the reader, and leaves every touch to the others.
private final class TouchKind: UIGestureRecognizer {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        ReaderSwipeClose.pointer = touches.contains { $0.type == .indirectPointer }
        state = .failed
    }
}

/// A reader's hosting controller, which reports when it has gone, however it was closed.
final class ReaderHostingController: UIHostingController<AnyView> {
    let requestId: String
    var onClosed: (() -> Void)?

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
    /// Removes the system Find menu (⌘F) while a book is open so BookWKWebView handles it.
    var removeFindMenu = false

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
        view.addGestureRecognizer(TouchKind(target: nil, action: nil))
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if removeFindMenu { UIMenuSystem.main.setNeedsRebuild() }
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        if removeFindMenu, builder.system == .main {
            builder.remove(menu: .find)
        }
        super.buildMenu(with: builder)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Gone for good (not just covered by something it presented): the close button's dismiss,
        // or the system's swipe down, which a cancelled swipe never reaches.
        guard isBeingDismissed || presentingViewController == nil else { return }
        if removeFindMenu { UIMenuSystem.main.setNeedsRebuild() }
        let closed = onClosed
        onClosed = nil
        closed?()
    }
}
