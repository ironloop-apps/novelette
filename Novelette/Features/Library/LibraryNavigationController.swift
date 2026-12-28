import SwiftUI
import UIKit

/// The Library tab, built the way Aidoku builds its library: a UIKit navigation controller with a
/// collection view controller at its root, so the large title, the search field, the grid, pull to
/// refresh and the zoom into a novel are all UIKit's own and follow the finger. It is the tab bar
/// controller's own child (see RootTabBarController), so tapping the tab again goes back to the
/// Library, or, already there, to the top of the grid, as UIKit does for its navigation tabs.
///
/// Pages pushed on it are SwiftUI screens in hosting controllers, given what the SwiftUI tabs get
/// from their surroundings: the app model, the router and the app's colours.
final class LibraryNavigationController: UINavigationController, RouteHost {
    let app: AppModel
    let router = Router()

    init(app: AppModel) {
        self.app = app
        super.init(nibName: nil, bundle: nil)
        router.host = self
        navigationBar.prefersLargeTitles = true
        viewControllers = [LibraryViewController(app: app, navigation: self)]
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Kept apart from the pages' titles: a hosted SwiftUI page's navigation title can otherwise
    /// replace the tab's own title (a UIKit and SwiftUI mix issue Aidoku works around the same way).
    private var storedTabBarItem: UITabBarItem?
    override var tabBarItem: UITabBarItem! {
        get { storedTabBarItem ?? super.tabBarItem }
        set { storedTabBarItem = newValue }
    }

    /// The Library grid at the root, for the readers' zoom (see ReaderPresenter).
    var library: LibraryViewController? { viewControllers.first as? LibraryViewController }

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
            .environment(\.router, router))
    }

    /// Presents a SwiftUI sheet above whatever is showing (the search, another sheet). What the view
    /// says of its size (`toolSheet`, `smallSheet`) counts only where SwiftUI presents it, so the same
    /// two shapes are given here. `detents` are for iPhone.
    @discardableResult
    func presentSheet(_ view: some View, detents: [UISheetPresentationController.Detent] = [.large()], small: Bool = false) -> UIViewController {
        let sheet = UIHostingController(rootView: hosted(view))
        if traitCollection.userInterfaceIdiom == .pad {
            // Before the sheet's controller is asked for: it is made for the style.
            sheet.modalPresentationStyle = .formSheet
            if !small { sheet.preferredContentSize = CGSize(width: ToolSheetSize.width, height: ToolSheetSize.height) }
            sheet.sheetPresentationController?.prefersGrabberVisible = true
        } else {
            sheet.sheetPresentationController?.detents = detents
        }
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(sheet, animated: true)
        return sheet
    }

    // MARK: RouteHost

    func push(_ route: Route, from source: String? = nil) {
        let page = page(for: route)
        if route.zooms { zoom(page) { ReaderZoomSources.shared.view(for: source) } }
        pushViewController(page, animated: true)
    }

    /// The page grows out of the cover that was tapped and shrinks back into it, as in Aidoku; where that
    /// isn't on the screen any more, or never was, out of the middle. It is this that lets a finger close it.
    func zoom(_ page: UIViewController, outOf cover: @escaping () -> UIView?) {
        guard #available(iOS 18.0, *) else { return }
        page.preferredTransition = .zoom { _ in cover() }
    }

    func setTabBarHidden(_ hidden: Bool) {
        let tabs = RootTabBarController.current
        // The Library shows its own selection toolbar.
        guard !(topViewController is LibraryViewController) else { tabs?.hideTabBar(hidden); return }
        // A pushed page selecting (the novel page's chapters), as Aidoku's novel page does it: the
        // toolbar comes up as the tab bar goes, and on the way back fades before it's hidden. UIKit
        // alone decides the toolbar here; with SwiftUI deciding it too, the page's size flipped
        // back and forth and the chapter list animated without end (measured on the simulator).
        if hidden {
            UIView.animate(withDuration: 0.3) {
                self.isToolbarHidden = false
                self.toolbar.alpha = 1
                tabs?.hideTabBar(true)
            }
        } else {
            UIView.animate(withDuration: 0.3) {
                self.toolbar.alpha = 0
                tabs?.hideTabBar(false)
            } completion: { _ in
                self.isToolbarHidden = true
                self.toolbar.alpha = 1
            }
        }
    }
}
