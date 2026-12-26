import SwiftUI
import UIKit

/// The iPad's places: a sidebar with all of them, a bar at the top with the main ones while it is put
/// away, and in a narrow window the phone's tabs (see AppPlace). The iPhone has none of this.
@available(iOS 18.0, *)
@MainActor
final class PadTabs: NSObject, UITabBarControllerDelegate, UITabBarController.Sidebar.Delegate {
    private weak var root: RootTabBarController?
    private let app: AppModel
    private let library: LibraryNavigationController
    private let defaults: UserDefaults
    private nonisolated(unsafe) var watch: NSObjectProtocol?

    /// The place last chosen, whatever the form shows it under.
    private(set) var place: AppPlace {
        didSet {
            guard place != oldValue else { return }
            defaults.set(place.rawValue, forKey: Self.placeKey)
            // The sidebar can be used while novels are selected: their toolbar and the hidden bar go with them.
            if place.shelf == nil, let library = library.library, library.isEditing { library.setEditing(false, animated: false) }
        }
    }
    private static let placeKey = "app.place"
    /// Put out on its side, where it stands beside the page. Upright it would lie over it.
    private static let sidebarKey = "app.sidebar"
    /// The change is the window's, not a choice. So is all until the window is up.
    private var turning = true
    private var appeared = false
    private var settling = false
    /// The form a tab was tapped in: a sidebar over the page goes as one is chosen from it.
    private var formTapped: AppPlace.Form?

    init(root: RootTabBarController, library: LibraryNavigationController, screen: @escaping (AppPlace) -> UIViewController,
         title: (AppPlace) -> (String, UIImage?)) {
        self.root = root
        self.library = library
        app = root.app
        defaults = root.app.defaults
        place = AppPlace.opening(saved: root.app.defaults.string(forKey: Self.placeKey), shelf: Self.shelf)
        super.init()
        let tabs = AppPlace.allCases.map { place -> UITab in
            let (name, image) = title(place)
            let tab = UITab(title: name, image: image, identifier: place.tab(in: .sidebar)) { _ in screen(place) }
            tab.preferredPlacement = AppPlace.tabs.contains(tab.identifier) ? .fixed : .sidebarOnly
            return tab
        }
        root.mode = .tabSidebar
        root.compactTabIdentifiers = AppPlace.tabs
        root.tabs = tabs
        root.delegate = self
        root.sidebar.delegate = self
        root.sidebar.isHidden = true
        settle()
        // It opens what a tapped notification is about, wherever the app was left.
        if place.shelf == nil { library.library?.loadViewIfNeeded() }
        root.registerForTraitChanges([UITraitHorizontalSizeClass.self]) { [weak self] (_: RootTabBarController, _: UITraitCollection) in self?.settle() }
        // The Library's own switch between its shelves is a choice of place too.
        watch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            // Not in the middle of the switch.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.followShelf() } }
        }
    }

    deinit { if let watch { NotificationCenter.default.removeObserver(watch) } }

    private static var shelf: LibraryShelf { LibraryShelf(rawValue: UserDefaults.standard.string(forKey: "library.shelf") ?? "") ?? .novels }

    var form: AppPlace.Form {
        guard let root, root.traitCollection.horizontalSizeClass != .compact else { return .compact }
        return root.sidebar.isHidden ? .bar : .sidebar
    }

    /// The screen on show; the Library's is in a holder.
    var shown: UIViewController? {
        guard let tab = root?.selectedTab else { return nil }
        return tab.viewController is LibraryHolder ? library : tab.viewController
    }

    func open(_ place: AppPlace) {
        self.place = place
        if let shelf = place.shelf { show(shelf) }
        settle()
    }

    /// The Library, on the shelf it was left on.
    func openLibrary() { open(.library(Self.shelf)) }

    /// The place under the tab it has in this form.
    private func settle() {
        guard let root, let tab = root.tab(forIdentifier: place.tab(in: form)), root.selectedTab !== tab else { return }
        if form == .compact, let page = place.settingsPage { app.settingsPage = page }
        settling = true
        defer { settling = false }
        // From Books to the Library is the same page in another tab: nothing should be seen of it.
        UIView.performWithoutAnimation { root.selectedTab = tab }
    }

    private func followShelf() {
        guard place.shelf != nil, place.shelf != Self.shelf else { return }
        place = .library(Self.shelf)
        settle()
    }

    private func show(_ shelf: LibraryShelf) {
        guard shelf != Self.shelf else { return }
        // A page of the other shelf's would stand over this one.
        library.popToRootViewController(animated: false)
        library.library?.show(shelf)
    }

    // MARK: The sidebar

    private func wantsSidebar(_ size: CGSize) -> Bool { size.width > size.height && defaults.bool(forKey: Self.sidebarKey) }

    private func setSidebar(for size: CGSize) {
        guard let root else { return }
        // On its side there is room for both; upright the system lays it over the page.
        root.sidebar.preferredLayout = size.width > size.height ? .tile : .automatic
        root.sidebar.isHidden = !wantsSidebar(size)
        settle()
        // Once what that sets going has been told.
        DispatchQueue.main.async { [weak self] in self?.turning = false }
    }

    /// Only now is it known how the window stands.
    func appears() {
        guard !appeared, let root else { return }
        appeared = true
        setSidebar(for: root.view.bounds.size)
    }

    func windowTurns(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        guard appeared, let root, (size.width > size.height) != (root.view.bounds.width > root.view.bounds.height) else { return }
        turning = true
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.setSidebar(for: size) }
    }

    func tabBarController(_ tabBarController: UITabBarController, sidebarVisibilityWillChange sidebar: UITabBarController.Sidebar,
                          animator: any UITabBarController.Sidebar.Animating) {
        let chosen = !turning
        animator.addCompletion { [weak self] in
            guard let self, let root = self.root else { return }
            let size = root.view.bounds.size
            if chosen, root.sidebar.isAvailable, size.width > size.height { self.defaults.set(!root.sidebar.isHidden, forKey: Self.sidebarKey) }
            self.settle()
            // The page has another width now.
            root.view.setNeedsLayout()
        }
    }

    func tabBarController(_ tabBarController: UITabBarController, sidebarAvailabilityDidChange sidebar: UITabBarController.Sidebar) { settle() }

    // MARK: Choosing

    func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
        formTapped = form
        if tab === tabBarController.selectedTab, let shown {
            root?.reselected(shown, history: tab.identifier == AppPlace.history.rawValue)
            // In a narrow window Downloads is shown in Settings; tapped, it is Settings.
            choose(tab)
        }
        return true
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelectTab tab: UITab, previousTab: UITab?) {
        if !settling { choose(tab) }
    }

    private func choose(_ tab: UITab) {
        defer { formTapped = nil }
        guard let chosen = AppPlace.chosen(tab: tab.identifier, in: formTapped ?? form, shelf: Self.shelf) else { return }
        place = chosen
        if let shelf = chosen.shelf { show(shelf) }
    }
}

/// Library and Books are two entries over one Library: whichever is chosen takes it in.
final class LibraryHolder: UIViewController {
    private let library: LibraryNavigationController

    init(_ library: LibraryNavigationController) {
        self.library = library
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard library.parent !== self else { return }
        if library.parent != nil {
            library.willMove(toParent: nil)
            library.viewIfLoaded?.removeFromSuperview()
            library.removeFromParent()
        }
        addChild(library)
        library.view.frame = view.bounds
        library.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(library.view)
        library.didMove(toParent: self)
    }

    override func contentScrollView(for edge: NSDirectionalRectEdge) -> UIScrollView? {
        library.parent === self ? library.topViewController?.contentScrollView(for: edge) : nil
    }

    override var childForStatusBarStyle: UIViewController? { library.parent === self ? library : nil }
    override var childForStatusBarHidden: UIViewController? { library.parent === self ? library : nil }
}
