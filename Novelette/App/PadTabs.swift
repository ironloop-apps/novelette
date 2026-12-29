import SwiftUI
import UIKit

/// The iPad's places: a sidebar with all of them, a bar at the top with the same five always while it is
/// put away, and in a narrow window the phone's tabs (see AppPlace). The iPhone has none of this.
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
    /// The entries only the sidebar has. The system keeps one that was chosen in its bar from then on, so
    /// they are hidden while the bar is out.
    private var extras: [UITab] = []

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
        extras = tabs.filter { $0.preferredPlacement == .sidebarOnly }
        root.mode = .tabSidebar
        root.compactTabIdentifiers = AppPlace.tabs
        root.tabs = tabs
        root.delegate = self
        root.sidebar.delegate = self
        root.sidebar.isHidden = true
        settle()
        tidyBar()
        // It opens what a tapped notification is about, wherever the app was left.
        if place.shelf == nil { library.library?.loadViewIfNeeded() }
        root.registerForTraitChanges([UITraitHorizontalSizeClass.self]) { [weak self] (_: RootTabBarController, _: UITraitCollection) in
            guard let self, !self.away else { return }
            self.settle()
            self.tidyBar()
        }
        // The Library's own switch between its shelves is a choice of place too, and so is a page of Settings.
        watch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            // Not in the middle of the switch.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.follow() } }
        }
    }

    deinit { if let watch { NotificationCenter.default.removeObserver(watch) } }

    /// The app switcher takes its pictures with the window turned and narrow (see RootTabBarController). The
    /// Library must not move to another tab for those: it came back in the wrong one, half laid out.
    private var away: Bool { app.scenePhase == .background }
    /// How the window stood when the sidebar was last set.
    private var onItsSide: Bool?

    /// Whether the sidebar was away as the app was left: the system brings it out for its pictures and leaves it.
    private var leftHidden: Bool?

    func wentAway() { leftHidden = root?.sidebar.isHidden }

    func cameBack() {
        guard appeared, let root else { return }
        let size = root.view.bounds.size
        UIView.performWithoutAnimation {
            if onItsSide != (size.width > size.height) {
                // Turned while the app was away.
                turning = true
                setSidebar(for: size)
            } else {
                if let leftHidden, root.traitCollection.horizontalSizeClass != .compact, root.sidebar.isHidden != leftHidden {
                    turning = true
                    root.sidebar.isHidden = leftHidden
                    DispatchQueue.main.async { [weak self] in self?.turning = false }
                }
                settle()
            }
        }
        follow()
        tidyBar()
    }

    private static var shelf: LibraryShelf { LibraryShelf(rawValue: UserDefaults.standard.string(forKey: "library.shelf") ?? "") ?? .novels }

    var form: AppPlace.Form {
        guard let root, root.traitCollection.horizontalSizeClass != .compact else { return .compact }
        if root.sidebar.isHidden { return .bar }
        return root.view.bounds.width > root.view.bounds.height ? .sidebar : .over
    }

    /// The screen on show; the Library's is in a holder.
    var shown: UIViewController? {
        guard let tab = root?.selectedTab else { return nil }
        return tab.viewController is LibraryHolder ? library : tab.viewController
    }

    func open(_ place: AppPlace) {
        self.place = place
        if let shelf = place.shelf { show(shelf) }
        settle(asked: true)
    }

    /// The Library, on the shelf it was left on.
    func openLibrary() { open(.library(Self.shelf)) }

    /// The place under the tab it has in this form; `asked`: also its page, with that tab on show already.
    private func settle(asked: Bool = false) {
        guard let root, let tab = root.tabs.first(where: { $0.identifier == place.tab(in: form) }), asked || root.selectedTab !== tab else { return }
        if tab.identifier == AppPlace.settings.rawValue, let page = place.settingsPage {
            // Before Settings itself has it, so that `follow` doesn't take the page before for a choice.
            UserDefaults.standard.set(page, forKey: Self.pageKey)
            app.settingsPage = page
        }
        guard root.selectedTab !== tab else { return }
        tab.isHidden = false
        settling = true
        defer { settling = false }
        // From Books to the Library is the same page in another tab: nothing should be seen of it.
        UIView.performWithoutAnimation { root.selectedTab = tab }
    }

    /// The bar has its five: nothing chosen in the sidebar stays behind in it.
    private func tidyBar() {
        guard let root, form == .bar || form == .compact else { return }
        for tab in extras where !tab.isHidden && root.selectedTab !== tab { tab.isHidden = true }
    }

    /// The page open in Settings, as Settings keeps it.
    private static let pageKey = "settings.page"

    private func follow() {
        guard !away else { return }
        // Another page was opened in Settings: that is where one is now, also with the sidebar out.
        if let page = place.settingsPage, root?.selectedTab?.identifier == AppPlace.settings.rawValue,
           let open = UserDefaults.standard.string(forKey: Self.pageKey), open != page { place = .settings }
        guard place.shelf != nil, place.shelf != Self.shelf else { return }
        place = .library(Self.shelf)
        settle()
    }

    /// Downloads or the words, shown there while the window has no sidebar, were left for the rest of Settings.
    func settingsListShows() {
        guard app.scenePhase == .active else { return }
        if place.settingsPage != nil, root?.selectedTab?.identifier == AppPlace.settings.rawValue { place = .settings }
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
        onItsSide = size.width > size.height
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
        guard !away, appeared, let root, (size.width > size.height) != (root.view.bounds.width > root.view.bounds.height) else { return }
        turning = true
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let self, !self.away else { return }
            self.setSidebar(for: size)
        }
    }

    func tabBarController(_ tabBarController: UITabBarController, sidebarVisibilityWillChange sidebar: UITabBarController.Sidebar,
                          animator: any UITabBarController.Sidebar.Animating) {
        let chosen = !turning && app.scenePhase == .active
        // In their places before it is seen; put away again once it is gone.
        for tab in extras where tab.isHidden { tab.isHidden = false }
        animator.addCompletion { [weak self] in
            guard let self, !self.away, let root = self.root else { return }
            let size = root.view.bounds.size
            if chosen, self.form != .compact, size.width > size.height { self.defaults.set(!root.sidebar.isHidden, forKey: Self.sidebarKey) }
            self.settle()
            self.tidyBar()
            // The page has another width now.
            root.view.setNeedsLayout()
            root.columnsMoved()
            self.library.library?.sidebarMoved()
        }
    }

    func tabBarController(_ tabBarController: UITabBarController, sidebarAvailabilityDidChange sidebar: UITabBarController.Sidebar) {
        if !away { settle() }
    }

    // MARK: Choosing

    func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
        guard app.scenePhase == .active else { return true }
        formTapped = form
        // Over the page the sidebar goes with the choice. What the bar has no tab for opens under the one it
        // belongs to at once, rather than in a tab of its own for that moment.
        if form == .over, let root, let chosen = AppPlace.chosen(tab: tab.identifier, in: .over, shelf: Self.shelf), chosen.tab(in: .bar) != tab.identifier {
            formTapped = nil
            if tab === root.selectedTab, let shown { root.reselected(shown, history: false) }
            root.sidebar.isHidden = true
            open(chosen)
            return false
        }
        if tab === tabBarController.selectedTab, let shown {
            root?.reselected(shown, history: tab.identifier == AppPlace.history.rawValue)
            // In a narrow window Downloads is shown in Settings; tapped, it is Settings.
            choose(tab)
        }
        return true
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelectTab tab: UITab, previousTab: UITab?) {
        // One the system chose for its pictures of the app, where a narrow window has no tab for Books, is put
        // right on the way back. Nobody chooses before the app is there.
        if !settling, app.scenePhase == .active { choose(tab) }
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
