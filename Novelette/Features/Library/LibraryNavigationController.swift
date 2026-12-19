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
        (tabBarController as? RootTabBarController)?.hideTabBar(hidden)
        // A pushed SwiftUI page's bottom-bar items (the novel page's selection actions) show in
        // this controller's toolbar, which stays hidden unless the page asks for it, as Aidoku's
        // novel page does. The Library itself shows and hides the toolbar on its own.
        if !(topViewController is LibraryViewController) { setToolbarHidden(!hidden, animated: true) }
    }
}
