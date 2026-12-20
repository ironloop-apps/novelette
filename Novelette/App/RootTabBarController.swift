import SwiftUI
import UIKit

/// The app's shell, as Aidoku's: a UIKit tab bar controller at the window's root. The Library is
/// a UIKit navigation controller tab; Updates, History, Browse and Settings are their SwiftUI
/// screens (each with its own navigation stack) in hosting controllers, as Aidoku hosts its
/// Settings. No SwiftUI container sits above any of them, so UIKit's navigation bars, large
/// titles and search fields, and SwiftUI's toolbars on hosted pages, all behave as UIKit's own.
final class RootTabBarController: UITabBarController, UITabBarControllerDelegate {
    /// The shell on show (the app has one window), for screens that hide the tab bar.
    static weak var current: RootTabBarController?

    enum Tab: Int, CaseIterable {
        case library, updates, history, browse, settings

        var title: String {
            switch self {
            case .library: return "Library"
            case .updates: return "Updates"
            case .history: return "History"
            case .browse: return "Browse"
            case .settings: return "Settings"
            }
        }

        /// The tab bar draws the filled symbol, as SwiftUI's tab items did.
        var symbol: String {
            switch self {
            case .library: return "books.vertical"
            case .updates: return "sparkles"
            case .history: return "clock"
            case .browse: return "safari"
            case .settings: return "gearshape"
            }
        }
    }

    let app: AppModel
    let library: LibraryNavigationController
    private var readers: ReaderPresenter?

    init(app: AppModel) {
        self.app = app
        library = LibraryNavigationController(app: app)
        super.init(nibName: nil, bundle: nil)
        Self.current = self
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        var controllers: [UIViewController] = []
        for tab in Tab.allCases {
            let controller: UIViewController
            switch tab {
            case .library: controller = library
            case .updates: controller = hosted(UpdatesView())
            case .history: controller = hosted(HistoryView())
            case .browse: controller = hosted(BrowseView())
            case .settings: controller = hosted(SettingsView())
            }
            let image = UIImage(systemName: tab.symbol + ".fill") ?? UIImage(systemName: tab.symbol)
            controller.tabBarItem = UITabBarItem(title: tab.title, image: image, tag: tab.rawValue)
            controllers.append(controller)
        }
        viewControllers = controllers
        selectedIndex = Tab.library.rawValue

        readers = ReaderPresenter(app: app, root: self) { [weak self] kind, id in
            switch kind {
            case .chapter: return self?.library.library?.readerZoomSource(novel: id)
            case .book: return self?.library.library?.readerZoomSource(book: id)
            }
        }
        PerfProbeView.install(in: view)
    }

    /// A SwiftUI tab: its screen (which holds its own navigation stack) with the app model and colours.
    private func hosted(_ screen: some View) -> UIViewController {
        TabHostingController(rootView: AnyView(screen.modifier(HostedAppStyle(app: app))))
    }

    /// Hides the tab bar while selecting, as Photos does, its place taken by a toolbar of actions.
    func hideTabBar(_ hidden: Bool) {
        if #available(iOS 18.0, *) {
            guard isTabBarHidden != hidden else { return }
            // As Aidoku: the property inside a plain animation. setTabBarHidden(_:animated:) left an
            // animation the UI tests never saw finish, so every later step waited a minute.
            UIView.animate(withDuration: CATransaction.animationDuration()) { self.isTabBarHidden = hidden }
        } else {
            tabBar.isHidden = hidden
        }
    }

    // MARK: Tapping the tab on show

    /// The Library is a navigation controller, which UIKit takes back to its root, then to the top,
    /// itself. A SwiftUI tab's stack is a navigation controller inside its hosting controller; it
    /// gets the same.
    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        if viewController === selectedViewController, viewController is TabHostingController {
            Self.reselect(viewController)
        }
        return true
    }

    private static func reselect(_ tab: UIViewController) {
        guard let stack = navigationController(in: tab) else { return }
        if stack.viewControllers.count > 1 {
            stack.popToRootViewController(animated: true)
        } else if let scroll = stack.topViewController?.contentScrollView(for: .top) ?? firstScrollView(in: stack.topViewController?.view) {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top), animated: true)
        }
    }

    private static func navigationController(in controller: UIViewController) -> UINavigationController? {
        for child in controller.children {
            if let stack = child as? UINavigationController { return stack }
            if let stack = navigationController(in: child) { return stack }
        }
        return nil
    }

    private static func firstScrollView(in view: UIView?) -> UIScrollView? {
        guard let view else { return nil }
        var queue = [view]
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if let scroll = next as? UIScrollView, !(next is UITextView) { return scroll }
            queue.append(contentsOf: next.subviews)
        }
        return nil
    }
}

/// A SwiftUI tab's hosting controller. Its tab bar item is kept apart from the screen's titles,
/// which a hosted navigation title can otherwise replace (Aidoku works around the same issue).
final class TabHostingController: UIHostingController<AnyView> {
    private var storedTabBarItem: UITabBarItem?
    override var tabBarItem: UITabBarItem! {
        get { storedTabBarItem ?? super.tabBarItem }
        set { storedTabBarItem = newValue }
    }
}
