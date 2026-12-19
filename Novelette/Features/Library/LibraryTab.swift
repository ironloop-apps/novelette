import SwiftUI
import UIKit

/// The Library tab. Built the way Aidoku builds its library: a UIKit navigation controller with a
/// collection view controller at its root, so the large title, the search field, the grid, pull to
/// refresh and the zoom into a novel are all UIKit's own and follow the finger. Made once and kept
/// while the app runs, so the tab keeps its place and pages across tab switches.
struct LibraryTab: View {
    @Environment(AppModel.self) private var app
    @Environment(\.readerZoom) private var readerZoom
    /// Selecting swaps the tab bar for a toolbar of actions, as in Photos and Files.
    @State private var hidesTabBar = false

    var body: some View {
        LibraryStack(app: app, readerZoom: readerZoom, hidesTabBar: $hidesTabBar, reselects: app.libraryReselects)
            .ignoresSafeArea()
            .toolbar(hidesTabBar ? .hidden : .automatic, for: .tabBar)
    }
}

private struct LibraryStack: UIViewControllerRepresentable {
    let app: AppModel
    let readerZoom: Namespace.ID?
    let hidesTabBar: Binding<Bool>
    let reselects: Int

    func makeUIViewController(context: Context) -> LibraryNavigationController {
        let controller = LibraryNavigationController(app: app, readerZoom: readerZoom, hidesTabBar: hidesTabBar)
        controller.reselects = reselects
        return controller
    }

    func updateUIViewController(_ controller: LibraryNavigationController, context: Context) {
        controller.readerZoom = readerZoom
        if reselects != controller.reselects {
            controller.reselects = reselects
            controller.tabReselected()
        }
    }
}

/// The Library's navigation controller. Pages pushed on it are SwiftUI screens in hosting
/// controllers, given what the SwiftUI tabs get from their surroundings: the app model, the
/// router, the reader zoom namespace and the app's colours.
final class LibraryNavigationController: UINavigationController, RouteHost {
    let app: AppModel
    let router = Router()
    var readerZoom: Namespace.ID?
    private let hidesTabBar: Binding<Bool>
    private var accentHex = ""
    private var accentWatch: NSObjectProtocol?

    init(app: AppModel, readerZoom: Namespace.ID?, hidesTabBar: Binding<Bool>) {
        self.app = app
        self.readerZoom = readerZoom
        self.hidesTabBar = hidesTabBar
        super.init(nibName: nil, bundle: nil)
        router.host = self
        navigationBar.prefersLargeTitles = true
        viewControllers = [LibraryViewController(app: app, navigation: self)]
    }

    required init?(coder: NSCoder) { fatalError() }

    var reselects = 0

    /// The tab tapped again: back to the Library, or, already there, to the top of the grid.
    func tabReselected() {
        if viewControllers.count > 1 { popToRootViewController(animated: true) }
        else { (viewControllers.first as? LibraryViewController)?.scrollToTop() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        applyAccent()
        accentWatch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAccent() }
        }
    }

    /// The accent colour from Display & Theme, which SwiftUI's tint at the root doesn't pass to UIKit.
    private func applyAccent() {
        let hex = UserDefaults.standard.string(forKey: "app.accent") ?? ""
        guard hex != accentHex else { return }
        accentHex = hex
        view.tintColor = UIColor(hexString: hex)
    }

    /// A route's page, hosted for this stack.
    func page(for route: Route) -> UIViewController {
        let page = UIHostingController(rootView: hosted(routeDestination(route)))
        // Pushed pages keep a small title, as Aidoku's do.
        page.navigationItem.largeTitleDisplayMode = .never
        if case .novel(_, let title) = route, !title.isEmpty { page.navigationItem.title = title }
        return page
    }

    /// A SwiftUI view with the environment the SwiftUI tabs have.
    func hosted(_ view: some View) -> AnyView {
        AnyView(view
            .modifier(HostedAppStyle(app: app))
            .environment(\.router, router)
            .environment(\.readerZoom, readerZoom))
    }

    /// Presents a SwiftUI sheet above whatever is showing (the search, another sheet).
    @discardableResult
    func presentSheet(_ view: some View, detents: [UISheetPresentationController.Detent] = [.large()]) -> UIViewController {
        let sheet = UIHostingController(rootView: hosted(view))
        sheet.sheetPresentationController?.detents = detents
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(sheet, animated: true)
        return sheet
    }

    // MARK: RouteHost

    func push(_ route: Route) {
        pushViewController(page(for: route), animated: true)
    }

    func setTabBarHidden(_ hidden: Bool) {
        if hidesTabBar.wrappedValue != hidden { hidesTabBar.wrappedValue = hidden }
        // UIKit's own call too: SwiftUI's preference may not reach the tab bar from this stack.
        if #available(iOS 18.0, *) { tabBarController?.setTabBarHidden(hidden, animated: true) }
    }
}
