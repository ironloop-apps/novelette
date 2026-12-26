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

    /// Before the pages in it are laid out, so that they turn and narrow together with the window.
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        if view.bounds.width > 0 { app.windowChanged(to: view.bounds.size) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        view.addSubview(AnimationProbe(frame: CGRect(x: 0, y: 0, width: 1, height: 1)))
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
        watchDownloads()
        watchNotices()
    }

    private func watchNotices() {
        let notice = withObservationTracking { app.notice } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.watchNotices() } }
        }
        if let notice { say(notice) }
    }

    /// Over whatever is on top; a sheet on its way out goes first.
    private func say(_ notice: String) {
        var top: UIViewController = self
        while let next = top.presentedViewController {
            guard !next.isBeingDismissed else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.say(notice) }
                return
            }
            top = next
        }
        app.notice = nil
        let alert = UIAlertController(title: notice, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        top.present(alert, animated: true)
    }

    /// Downloads that failed show as a badge on Settings, where they are, as the system's own
    /// Settings shows what needs a look.
    private func watchDownloads() {
        let failed = withObservationTracking { app.downloads.failed.count } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.watchDownloads() } }
        }
        viewControllers?.first { $0.tabBarItem.tag == Tab.settings.rawValue }?.tabBarItem.badgeValue = failed == 0 ? nil : "\(failed)"
    }

    /// A SwiftUI tab: its screen (which holds its own navigation stack) with the app model and colours.
    private func hosted(_ screen: some View) -> UIViewController {
        TabHostingController(rootView: AnyView(screen.modifier(HostedAppStyle(app: app))))
    }

    /// Hides the tab bar while selecting, as Photos does, its place taken by a toolbar of actions.
    func hideTabBar(_ hidden: Bool) {
        if #available(iOS 18.0, *) {
            guard isTabBarHidden != hidden else { return }
            // As Aidoku: the property inside a plain animation.
            UIView.animate(withDuration: CATransaction.animationDuration()) { self.isTabBarHidden = hidden }
        } else {
            tabBar.isHidden = hidden
        }
    }

    // MARK: Keyboard

    override var canBecomeFirstResponder: Bool { true }

    /// ⌘1 to ⌘5 open the tabs, listed when ⌘ is held on an iPad keyboard.
    override var keyCommands: [UIKeyCommand]? {
        // Not under a reader or a sheet, where the tab would change unseen.
        guard presentedViewController == nil else { return nil }
        var commands = Tab.allCases.map { tab in
            UIKeyCommand(title: tab.title, action: #selector(openTab(_:)), input: "\(tab.rawValue + 1)", modifierFlags: .command)
        }
        if selectedViewController === library, library.topViewController === library.library {
            commands.append(UIKeyCommand(title: "Search Library", action: #selector(findInLibrary), input: "f", modifierFlags: .command))
        } else if let title = PageSearch.shared.current?.title ?? pageSearch?.searchBar.placeholder {
            commands.append(UIKeyCommand(title: title, action: #selector(findOnPage), input: "f", modifierFlags: .command))
        }
        if let stack = selectedStack, stack.viewControllers.count > 1 {
            commands.append(UIKeyCommand(title: "Back", action: #selector(goBack), input: "[", modifierFlags: .command))
        }
        // While novels or chapters are selected the tab bar is away, and Escape leaves them alone.
        if canEscape { commands.append(UIKeyCommand(action: #selector(escape), input: UIKeyCommand.inputEscape)) }
        return commands
    }

    /// The search field of a UIKit page. SwiftUI's pages say it themselves (see PageSearch).
    private var pageSearch: UISearchController? { selectedStack?.topViewController?.navigationItem.searchController }

    private var canEscape: Bool {
        if #available(iOS 18.0, *), isTabBarHidden { return false }
        return PageSearch.shared.current?.isOpen == true || pageSearch?.isActive == true || (selectedStack?.viewControllers.count ?? 0) > 1
    }

    /// One thing at a time: the search first, then the page.
    @objc private func escape() {
        if let search = PageSearch.shared.current, search.isOpen { return search.set(false) }
        if let search = pageSearch, search.isActive { search.isActive = false; return }
        goBack()
    }

    @objc private func findOnPage() {
        if let search = PageSearch.shared.current { return search.set(true) }
        guard let search = pageSearch else { return }
        search.isActive = true
        DispatchQueue.main.async { search.searchBar.becomeFirstResponder() }
    }

    private var selectedStack: UINavigationController? {
        guard let selected = selectedViewController else { return nil }
        return selected as? UINavigationController ?? Self.navigationController(in: selected)
    }

    @objc private func goBack() { selectedStack?.popViewController(animated: true) }

    @objc private func findInLibrary() { library.library?.findInLibrary() }

    @objc private func openTab(_ command: UIKeyCommand) {
        guard let number = command.input.flatMap(Int.init), let tab = Tab(rawValue: number - 1) else { return }
        selectedIndex = tab.rawValue
    }

    // MARK: Tapping the tab on show

    /// The Library is a navigation controller, which UIKit takes back to its root, then to the top,
    /// itself. A SwiftUI tab's stack is a navigation controller inside its hosting controller; it
    /// gets the same.
    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        if viewController === selectedViewController, viewController is TabHostingController {
            if viewController.tabBarItem.tag == Tab.history.rawValue, resumesFromHistory, Self.isAtRootTop(viewController) {
                app.historyReselected += 1
            } else {
                Self.reselect(viewController)
            }
        }
        return true
    }

    /// Settings › Display & Theme; on unless switched off, as in Aidoku.
    nonisolated static let resumeFromHistoryKey = "history.resumeOnReselect"
    private var resumesFromHistory: Bool { UserDefaults.standard.object(forKey: Self.resumeFromHistoryKey) as? Bool ?? true }

    /// Nothing pushed and the list already at its top, so a tap has nowhere left to go.
    private static func isAtRootTop(_ tab: UIViewController) -> Bool {
        guard let stack = navigationController(in: tab), stack.viewControllers.count == 1,
              let scroll = rootScrollView(of: stack) else { return false }
        return scroll.contentOffset.y <= -scroll.adjustedContentInset.top + 1
    }

    private static func rootScrollView(of stack: UINavigationController) -> UIScrollView? {
        stack.topViewController?.contentScrollView(for: .top) ?? firstScrollView(in: stack.topViewController?.view)
    }

    private static func reselect(_ tab: UIViewController) {
        guard let stack = navigationController(in: tab) else { return }
        if stack.viewControllers.count > 1 {
            stack.popToRootViewController(animated: true)
        } else if let scroll = rootScrollView(of: stack) {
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


/// For the UI tests: the animations still running in every window when the label is read,
/// as "view type: keys", to find what keeps the app from settling.
private final class AnimationProbe: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityIdentifier = "app.animations"
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The page on show: toolbar, tab bar, safe area and the first list's frame.
    private func layoutState() -> String {
        guard let tabs = window?.rootViewController as? UITabBarController else { return "no tabs" }
        func r(_ v: CGFloat) -> String { String(format: "%.0f", v) }
        func f(_ rect: CGRect) -> String { "\(r(rect.minY))+\(r(rect.height))" }
        var parts = ["tabBar hidden \(tabs.tabBar.isHidden) \(f(tabs.tabBar.frame))"]
        if #available(iOS 18.0, *) { parts.append("isTabBarHidden \(tabs.isTabBarHidden)") }
        if let nav = tabs.selectedViewController as? UINavigationController, let top = nav.topViewController {
            parts.append("toolbar hidden \(nav.isToolbarHidden) alpha \(r(nav.toolbar.alpha * 100)) \(f(nav.toolbar.frame))")
            parts.append("page \(type(of: top)) safe bottom \(r(top.view.safeAreaInsets.bottom)) frame \(f(top.view.frame))")
            func firstList(_ v: UIView) -> UICollectionView? {
                if let c = v as? UICollectionView { return c }
                for sub in v.subviews { if let c = firstList(sub) { return c } }
                return nil
            }
            if let list = firstList(top.view) { parts.append("list \(f(list.convert(list.bounds, to: top.view)))") }
        }
        return parts.joined(separator: " | ")
    }

    override var accessibilityLabel: String? {
        get {
            var found: [String] = []
            func walk(_ layer: CALayer) {
                if let keys = layer.animationKeys(), !keys.isEmpty {
                    let owner = layer.delegate.map { String(describing: type(of: $0)) } ?? String(describing: type(of: layer))
                    found.append("\(owner): \(keys.joined(separator: ","))")
                }
                layer.sublayers?.forEach(walk)
            }
            for scene in UIApplication.shared.connectedScenes {
                for window in (scene as? UIWindowScene)?.windows ?? [] { walk(window.layer) }
            }
            // Grouped by owner, so a sample reads "UICollectionView×3: bounds.size…".
            var groups: [(String, Int)] = []
            for entry in found {
                if let i = groups.firstIndex(where: { $0.0 == entry }) { groups[i].1 += 1 } else { groups.append((entry, 1)) }
            }
            let animations = found.isEmpty ? "none" : "\(found.count): " + groups.map { "\($0.0) ×\($0.1)" }.joined(separator: " | ")
            let counts = PerfProbe.shared.counts
            let updates = counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: " ")
            return layoutState() + " | " + updates + " || " + animations
        }
        set {}
    }
}
