import SwiftUI
import UIKit
import Observation

/// The Library: both shelves in one collection view, at the root of the tab's UIKit navigation
/// controller. Laid out as Aidoku's library is: a large title with the search field under it, a
/// header row that scrolls with the covers, a More menu for selecting, layout, sort and filters,
/// and editing with Select All and Done in the bar and the actions in a toolbar.
final class LibraryViewController: UIViewController {
    private let app: AppModel
    private weak var navigation: LibraryNavigationController?
    private let defaults = UserDefaults.standard

    // MARK: State

    /// Kept between launches: the Library opens on the shelf it was left on.
    private var shelf: LibraryShelf {
        didSet {
            defaults.set(shelf.rawValue, forKey: Keys.shelf)
            LibraryHeaderView.startingShelf = shelf
        }
    }
    private var novelQuery: NovelShelfQuery { didSet { saveNovelQuery(old: oldValue) } }
    private var bookQuery: BookShelfQuery { didSet { saveBookQuery(old: oldValue) } }
    private var usesList: Bool { didSet { defaults.set(usesList, forKey: Keys.list) } }

    /// The keys @AppStorage used before, so choices carry over.
    private enum Keys {
        static let shelf = "library.shelf", list = "library.layout.list"
        static let sort = "library.sort.v2", oldestFirst = "library.sort.oldestFirst"
        static let update = "library.filter.updates", status = "library.filter.status", source = "library.filter.source"
        static let sourceExclude = "library.filter.sourceExclude", categories = "library.filter.categories"
        static let bookSort = "books.sort", bookView = "books.view", bookSource = "books.filter.source"
        static let bookReversed = "books.sort.reversed"
        static let downloaded = "library.filter.downloaded", bookDownloaded = "books.filter.downloaded"
    }

    private var novels: [LibraryNovel] = []
    private var bookGroups: [BookShelfQuery.Group] = []
    private var looseBooks = 0
    /// What each list was last worked out from: it is worked out again only when one of these changes.
    private var novelInputs: NovelInputs?
    private var bookInputs: BookInputs?
    private struct NovelInputs: Equatable { var library: [LibraryNovel]; var query: NovelShelfQuery; var sources: [String: String]; var downloaded: Set<String> }
    private struct BookInputs: Equatable { var books: [Publication]; var query: BookShelfQuery; var downloaded: Set<String> }
    private var downloaded: Set<String> = []
    private var downloadRevision = -1
    private var gridInputs: [AnyHashable] = []
    private var appearanceKey: String?
    private var titleColor: UIColor?

    // MARK: Views

    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
    private var dataSource: UICollectionViewDiffableDataSource<String, String>!
    /// What the grid shows, by section; `items` by snapshot key.
    private var sections: [CoverGridSection] = []
    private var items: [String: CoverGridItem] = [:]
    private weak var header: LibraryHeaderView?
    /// Measures the header row, so the layout gives it its exact height whenever what it shows changes.
    private let sizingHeader = LibraryHeaderView()
    private var headerHeight: CGFloat = 0
    private var measuredWidth: CGFloat = 0
    private var measuredContent: LibraryHeaderView.Content?
    private let emptyView = EmptyStateView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let refreshControl = UIRefreshControl()
    private let selectionFeedback = UISelectionFeedbackGenerator()

    private lazy var moreItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), style: .plain, target: nil, action: nil)
        item.accessibilityLabel = "More"
        item.accessibilityIdentifier = "library.more"
        // Built each time it opens, so it is never replaced while open.
        item.menu = UIMenu(identifier: LibraryViewController.moreMenuID,
                           children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.moreMenuElements() ?? []) }])
        return item
    }()
    private static let moreMenuID = UIMenu.Identifier("library.more.menu")
    private lazy var doneItem: UIBarButtonItem = {
        let item = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(endSelecting))
        item.accessibilityIdentifier = "library.done"
        return item
    }()
    private lazy var selectAllItem: UIBarButtonItem = {
        let item = UIBarButtonItem(title: "Select All", style: .plain, target: self, action: #selector(toggleSelectAll))
        item.accessibilityIdentifier = "library.bulk.all"
        return item
    }()
    private lazy var removeItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "trash"), style: .plain, target: self, action: #selector(removeSelected))
        item.accessibilityLabel = "Remove from Library"
        item.accessibilityIdentifier = "library.bulk.remove"
        if #unavailable(iOS 26.0) { item.tintColor = .systemRed }
        return item
    }()
    private let countLabel = UILabel()
    private lazy var actionsItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), style: .plain, target: nil, action: nil)
        item.accessibilityLabel = "Actions"
        item.accessibilityIdentifier = "library.bulk.actions"
        item.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.bulkMenuElements() ?? []) }])
        return item
    }()

    // MARK: Setup

    init(app: AppModel, navigation: LibraryNavigationController) {
        self.app = app
        self.navigation = navigation
        let d = UserDefaults.standard
        shelf = LibraryShelf(rawValue: d.string(forKey: Keys.shelf) ?? "") ?? .novels
        LibraryHeaderView.startingShelf = shelf
        var novels = NovelShelfQuery()
        novels.sort = NovelShelfQuery.Sort(rawValue: d.string(forKey: Keys.sort) ?? "") ?? .latest
        novels.oldestFirst = d.bool(forKey: Keys.oldestFirst)
        novels.update = NovelShelfQuery.UpdateFilter(rawValue: d.string(forKey: Keys.update) ?? "") ?? .all
        novels.status = NovelShelfQuery.StatusFilter(rawValue: d.string(forKey: Keys.status) ?? "") ?? .any
        novels.source = d.string(forKey: Keys.source) ?? ""
        novels.sourceExclude = d.bool(forKey: Keys.sourceExclude)
        novels.downloadedOnly = d.bool(forKey: Keys.downloaded)
        novels.categoryFilters = NovelShelfQuery.decodeFilters(d.string(forKey: Keys.categories) ?? "{}")
        novelQuery = novels
        var books = BookShelfQuery()
        books.sort = BookShelfQuery.Sort(rawValue: d.string(forKey: Keys.bookSort) ?? "") ?? .lastRead
        books.view = BookShelfQuery.ViewAs(rawValue: d.string(forKey: Keys.bookView) ?? "") ?? .books
        books.source = d.string(forKey: Keys.bookSource) ?? ""
        books.downloadedOnly = d.bool(forKey: Keys.bookDownloaded)
        // Its own direction; until one is chosen, the one both shelves used to share.
        books.reversed = d.object(forKey: Keys.bookReversed) as? Bool ?? novels.oldestFirst
        bookQuery = books
        usesList = d.bool(forKey: Keys.list)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Library"
        navigationItem.largeTitleDisplayMode = .always
        navigationItem.rightBarButtonItems = [moreItem]

        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "Search"
        navigationItem.searchController = search
        // As Aidoku: off for the first layout so the field shows, on from viewDidAppear so it tucks
        // away with the scroll. (Left off until the first drag, the pinned field overlapped the
        // grid's first row: iOS doesn't count a pinned stacked field in the grid's top inset.)
        navigationItem.hidesSearchBarWhenScrolling = false

        configureCollectionView()

        emptyView.translatesAutoresizingMaskIntoConstraints = false
        emptyView.isHidden = true
        view.addSubview(emptyView)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            emptyView.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            emptyView.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor, constant: 30),
            emptyView.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 32),
            emptyView.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -32),
            emptyView.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            spinner.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
        ])

        countLabel.font = .preferredFont(forTextStyle: .subheadline)
        countLabel.textColor = .secondaryLabel
        countLabel.accessibilityIdentifier = "library.bulk.count"
        let countItem = UIBarButtonItem(customView: countLabel)
        if #available(iOS 26.0, *) { countItem.hidesSharedBackground = true }
        toolbarItems = [removeItem, .flexibleSpace(), countItem, .flexibleSpace(), actionsItem]

        gridInputs = currentGridInputs()
        readAppearance()
        appearanceWatch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.readAppearance() else { return }
                self.apply(self.sections, reload: true)
            }
        }
        // Larger text makes the header row taller, and the List layout's rows.
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: LibraryViewController, _: UITraitCollection) in
            controller.sizingHeader.invalidateTextSizes()
            controller.header?.invalidateTextSizes()
            controller.header?.configure(controller.headerContent())
            controller.updateHeaderHeight(force: true)
            controller.collectionView.collectionViewLayout.invalidateLayout()
        }
        refresh(animated: false)
        track()
        // A notification tap can ask for a novel before this screen existed.
        DispatchQueue.main.async { [weak self] in
            self?.openRequestedNovel()
            self?.openRequestedAnswer()
        }
        // For the tours: a notification about this novel is tapped a while after a chapter was opened.
        // Counted from the start instead, it came before the chapter on a slow machine.
        if app.isUITesting, let novel = UserDefaults.standard.string(forKey: "novelTapped") {
            Task { [weak app = self.app] in
                while app != nil, app?.readerRequest == nil { try? await Task.sleep(nanoseconds: 500_000_000) }
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                app?.openNovelFromPush = novel
            }
        }
        // For the tours: a notification about a book is tapped a while after a chapter was opened.
        if app.isUITesting, let kind = UserDefaults.standard.string(forKey: "answerTappedOverChapter") {
            Task { [weak app = self.app] in
                while app != nil, app?.readerRequest == nil { try? await Task.sleep(nanoseconds: 500_000_000) }
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                app?.openAnswerFromPush = LiveEvent(type: kind, id: "tapped", publicationId: "b-1", status: "done")
            }
        }
        // The Books shelf shows its saved list at once and refreshes when stale.
        Task {
            await app.loadPublications()
            // For the tours: a notification about an answer in the first sample book was tapped.
            if app.isUITesting, let kind = UserDefaults.standard.string(forKey: "answerTapped") {
                app.openAnswerFromPush = LiveEvent(type: kind, id: "tapped", publicationId: "b-1", status: "done")
            }
        }
        Task { await app.shelves.load() }
    }

    private var appearanceWatch: NSObjectProtocol?

    /// The AI shelves above the Books grid ("Next from Your Library", "You Might Like"), hosted
    /// once and moved into whichever header row is on screen.
    private lazy var shelvesHost: UIHostingController<AnyView> = {
        let host = UIHostingController(rootView: AnyView(BookShelvesView(
            openBook: { [weak self] book, source in self?.openBookPage(book, from: source) },
            openDiscover: { [weak self] book in self?.navigation?.presentSheet(DiscoverBookSheet(book: book)) },
            openActive: { [weak self] in
                guard let self else { return }
                let gets = self.app.shelves.gets
                self.navigation?.presentSheet(ActiveGetSheet(only: gets.count == 1 ? gets[0].id : nil))
            },
            openDiscoverAll: { [weak self] in self?.openDiscoverAll() })
            .environment(app)
            // Pinned to the top of the header's slot. The shelves redraw as soon as they change
            // (the saved Continue Reading row arriving at launch) and the slot follows a few
            // frames later; centred, the taller shelves spilled up over the title and search field
            // in the meantime (recorded: seven frames on a cold start on Books). The zero minimum
            // matters: without one the frame is never shorter than the shelves, and was itself centred.
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)))
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        addChild(host)
        host.didMove(toParent: self)
        return host
    }()

    /// The shelves' height in the header row: only on the Books shelf, and not while searching or filtering.
    private func shelvesHeight() -> CGFloat {
        guard shelf == .books, bookQuery.text.isEmpty, bookQuery.activeFilters == 0 else { return 0 }
        return ShelfLayout.height(app.shelves, pad: app.roomy, traits: traitCollection)
    }

    private func openDiscoverAll() {
        guard let navigation else { return }
        let search = DiscoverSearch(), opening = PoolOpening()
        let page = UIHostingController(rootView: navigation.hosted(DiscoverAllView(search: search, open: { [weak navigation] book in
            navigation?.presentSheet(DiscoverBookSheet(book: book))
        }, openAny: { [weak navigation] book in
            guard let navigation else { return }
            // One that is here opens as itself.
            opening.open(book, app: navigation.app, here: { [weak navigation] in navigation?.push(.book($0)) },
                         new: { [weak navigation] in navigation?.presentSheet(PoolBookSheet(book: $0, like: false)) })
        }, left: { opening.cancel() })))
        page.navigationItem.largeTitleDisplayMode = .never
        let field = UISearchController(searchResultsController: nil)
        field.searchResultsUpdater = search
        field.obscuresBackgroundDuringPresentation = false
        field.searchBar.placeholder = "Title, Author, or What It's About"
        page.navigationItem.searchController = field
        // Shown from the start, as in Apple's list pages; hidden until pulled, it went unseen.
        page.navigationItem.hidesSearchBarWhenScrolling = false
        // The search controller holds its updater weakly; the page's view holds `search`.

        navigation.pushViewController(page, animated: true)
    }

    private func openDownloads() {
        endSelecting()
        navigation?.push(.downloads)
    }

    /// `source`: the shelf's cover, of the two that a book may have here.
    private func openBookPage(_ book: Publication, from source: String? = nil) {
        guard let navigation else { return }
        let page = navigation.page(for: .book(book)), id = book.id
        navigation.zoom(page) { [weak self] in self?.shelfCover(source) ?? self?.coverInView("book:" + id) }
        navigation.pushViewController(page, animated: true)
    }

    private func configureCollectionView() {
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.delaysContentTouches = false
        // Dragging the grid puts the keyboard away, as it does in Apple's lists.
        collectionView.keyboardDismissMode = .onDrag
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        // As in Aidoku and Photos: selection is the collection view's own, so a drag across covers
        // (one finger while selecting, two at any time) selects them.
        collectionView.allowsMultipleSelection = true
        collectionView.allowsSelectionDuringEditing = true
        collectionView.allowsMultipleSelectionDuringEditing = true
        refreshControl.addTarget(self, action: #selector(pulledToRefresh), for: .valueChanged)
        collectionView.refreshControl = refreshControl
        // First in the view, so the navigation bar follows it: the large title and search collapse with it.
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        setContentScrollView(collectionView, for: .all)

        let grid = UICollectionView.CellRegistration<CoverCell, String> { [weak self] cell, _, key in
            guard let self, let item = self.items[key] else { return }
            cell.configure(item, api: self.app.api, titleColor: self.titleColor)
            cell.setEditing(self.isEditing, animated: false)
        }
        let list = UICollectionView.CellRegistration<CoverListCell, String> { [weak self] cell, _, key in
            guard let self, let item = self.items[key] else { return }
            cell.configure(item, api: self.app.api, titleColor: self.titleColor)
            cell.setEditing(self.isEditing, animated: false)
        }
        dataSource = UICollectionViewDiffableDataSource<String, String>(collectionView: collectionView) { [weak self] collectionView, indexPath, key in
            if self?.usesList == true {
                return collectionView.dequeueConfiguredReusableCell(using: list, for: indexPath, item: key)
            }
            return collectionView.dequeueConfiguredReusableCell(using: grid, for: indexPath, item: key)
        }
        let top = UICollectionView.SupplementaryRegistration<LibraryHeaderView>(elementKind: LibraryHeaderView.kind) { [weak self] header, _, _ in
            guard let self else { return }
            self.header = header
            header.onShelf = { [weak self] shelf in self?.switchShelf(to: shelf) }
            header.categoryItems = { [weak self] in self?.categoryMenuElements() ?? [] }
            header.onDownloads = { [weak self] in self?.openDownloads() }
            header.attachShelves(self.shelvesHost.view)
            header.configure(self.headerContent())
        }
        let shelfTitle = UICollectionView.SupplementaryRegistration<ShelfTitleView>(elementKind: UICollectionView.elementKindSectionHeader) { [weak self] view, _, indexPath in
            guard let self, self.sections.indices.contains(indexPath.section) else { return }
            view.configure(self.sections[indexPath.section].title)
        }
        dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
            if kind == LibraryHeaderView.kind {
                return collectionView.dequeueConfiguredReusableSupplementary(using: top, for: indexPath)
            }
            return collectionView.dequeueConfiguredReusableSupplementary(using: shelfTitle, for: indexPath)
        }
    }

    private func makeConfiguration() -> UICollectionViewCompositionalLayoutConfiguration {
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.interSectionSpacing = 6
        configuration.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: headerHeight > 0 ? .absolute(headerHeight) : .estimated(80)),
            elementKind: LibraryHeaderView.kind, alignment: .top)]
        return configuration
    }

    /// The header row's height for what it shows now; the layout is told only when it changes.
    private func updateHeaderHeight(force: Bool = false) {
        let width = collectionView.bounds.width - collectionView.safeAreaInsets.left - collectionView.safeAreaInsets.right
        let content = headerContent()
        guard width > 0, force || content != measuredContent || collectionView.bounds.width != measuredWidth else { return }
        measuredWidth = collectionView.bounds.width
        measuredContent = content
        sizingHeader.configure(content)
        let height = sizingHeader.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                                          withHorizontalFittingPriority: .required,
                                                          verticalFittingPriority: .fittingSizeLevel).height.rounded(.up)
        guard force || abs(height - headerHeight) > 0.5 else { return }
        let grown = headerHeight > 0 ? height - headerHeight : 0
        // Scrolled past it: the covers being looked at stay where they are.
        let past = readerScrolled && collectionView.contentOffset.y + collectionView.adjustedContentInset.top > headerHeight
        // At its top with the large title out: it stays out. As the shelves came in, an iPad folded the
        // title away in the same frame, and the whole page jumped up by its height.
        let titleOut = app.isPad && headerHeight > 0 && !collectionView.isTracking && !collectionView.isDecelerating
            && openBarHeight - noteBar() <= 4
            && collectionView.contentOffset.y <= -collectionView.adjustedContentInset.top + 1
        headerHeight = height
        (collectionView.collectionViewLayout as? UICollectionViewCompositionalLayout)?.configuration = makeConfiguration()
        // Not under a finger or in a fling, which would stop there.
        if past, grown != 0, !force, !collectionView.isTracking, !collectionView.isDecelerating {
            collectionView.layoutIfNeeded()
            collectionView.contentOffset.y += grown
        }
        // A header that grows or shrinks under a grid at its top (the Books shelves arriving
        // after launch, 79 to 887 points) left the grid part way down or the search field folded.
        holdAtTop(force: titleOut)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // A new width (rotation, iPad split view) can rewrap the header's note.
        // Not the app switcher's widths, though: there and back, the grid would come out a little off its place.
        if collectionView.bounds.width != measuredWidth, measuredWidth == 0 || app.scenePhase != .background { updateHeaderHeight() }
        // Corrected in the layout pass itself, before the frame is drawn: settled a turn of the
        // run loop later, the first frames at launch showed the grid off its top (seen on a phone).
        if holding { settleNow(force: holdForced) }
        updateMetricsProbe()
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        PickerTrace.shared.onDone = { [weak self] in self?.updateMetricsProbe() }
        holdAtTop(force: leftAtTop)
        settleNow(force: leftAtTop)
    }

    /// For the UI tests: where the grid, the bar and the search field are, read as one label.
    private let metricsProbe = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))

    private func updateMetricsProbe() {
        if metricsProbe.superview == nil {
            metricsProbe.isAccessibilityElement = true
            metricsProbe.accessibilityIdentifier = "library.metrics"
            metricsProbe.isUserInteractionEnabled = false
            view.addSubview(metricsProbe)
        }
        let bar = navigationController?.navigationBar
        let field = navigationItem.searchController?.searchBar
        let header = collectionView.visibleSupplementaryViews(ofKind: LibraryHeaderView.kind).first
            ?? collectionView.subviews.first { $0 is LibraryHeaderView }
        func r(_ v: CGFloat) -> String { String(format: "%.0f", v) }
        func f(_ rect: CGRect?) -> String { rect.map { "\(r($0.minY))+\(r($0.height))" } ?? "-" }
        metricsProbe.accessibilityLabel = [
            "offset \(r(collectionView.contentOffset.y))",
            "adjTop \(r(collectionView.adjustedContentInset.top))",
            "inset \(r(collectionView.contentInset.top))",
            "safe \(r(view.safeAreaInsets.top))",
            "bar \(f(bar.map { $0.convert($0.bounds, to: view) }))",
            "field \(f(field.map { $0.convert($0.bounds, to: view) })) hidden \(field?.isHidden ?? true) alpha \(r((field?.alpha ?? 0) * 100))",
            "hides \(navigationItem.hidesSearchBarWhenScrolling)",
            "placement \(navigationItem.searchBarPlacement.rawValue)",
            "header \(f(header.map { $0.convert($0.bounds, to: view) }))",
        ].joined(separator: " | ") + (PickerTrace.shared.text.isEmpty ? "" : " | picker " + PickerTrace.shared.text)
    }

    private func makeLayout() -> UICollectionViewLayout {
        let configuration = makeConfiguration()
        return UICollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
            guard let self else { return nil }
            let titled = self.sections.indices.contains(index) && !self.sections[index].title.isEmpty
            if self.usesList { return CoverLayout.list(environment, header: titled) }
            let columns = CoverLayout.columns(width: environment.container.effectiveContentSize.width, density: self.app.gridDensity,
                                              pad: self.app.isPad, custom: self.app.isPad ? self.app.customColumnsPad : self.app.customColumnsPhone,
                                              large: environment.traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
            return CoverLayout.grid(environment, columns: columns, header: titled)
        }, configuration: configuration)
    }

    /// Whether the grid was at its top, search field out, when another tab or page covered it.
    /// UIKit folds the field on the way back once the grid has been dragged at all (measured: a
    /// drag that left the grid at its top, then Browse and back, came back with the field folded);
    /// a grid left at its top comes back to its top, one left further down stays where it was.
    private var leftAtTop = false

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let fieldOut = (navigationItem.searchController?.searchBar.bounds.height ?? 0) > 4
        leftAtTop = fieldOut && collectionView.contentOffset.y <= -collectionView.adjustedContentInset.top + 1
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // A page pushed above may have shown the toolbar; here it belongs to selecting.
        navigationController?.setToolbarHidden(!isEditing, animated: animated)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !navigationItem.hidesSearchBarWhenScrolling { navigationItem.hidesSearchBarWhenScrolling = true }
        holdAtTop(force: leftAtTop)
        updateMetricsProbe()
    }

    // MARK: Watching the app model

    /// UIKit doesn't redraw from @Observable state by itself before iOS 26, so the controller
    /// watches what it shows and refreshes on the next turn of the main loop after any of it changes.
    private func track() {
        withObservationTracking {
            _ = app.credentials
            _ = app.library; _ = app.categories; _ = app.libraryLoaded; _ = app.libraryError; _ = app.showingCachedLibrary
            _ = app.downloads.place; _ = app.downloads.waiting; _ = app.books.coming
            _ = app.sourceNames; _ = app.blurNsfwCovers; _ = app.downloads.revision; _ = app.openNovelFromPush; _ = app.openAnswerFromPush
            _ = app.publications; _ = app.publicationsLoaded; _ = app.publicationsError; _ = app.books.installed
            _ = app.gridDensity; _ = app.customColumnsPhone; _ = app.customColumnsPad
            _ = app.shelves.revision
            // Everything the shelves' height depends on. `revision` alone came a server call after new
            // shelves were drawn, and the header stayed too short for them until then.
            _ = ShelfLayout.height(app.shelves, pad: app.roomy, traits: traitCollection)
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.modelChanged()
                    self.track()
                }
            }
        }
    }

    private func openRequestedNovel() {
        guard let id = app.openNovelFromPush else { return }
        app.openNovelFromPush = nil
        // It would open unseen under a reader or a sheet: those close first. A reader keeps its
        // place, as from its close button.
        if app.readerRequest != nil || app.bookRequest != nil {
            app.readerRequest = nil
            app.bookRequest = nil
        } else if let tabs = navigation?.tabBarController, tabs.presentedViewController != nil {
            tabs.dismiss(animated: true)
        }
        // A page opened over Select mode would keep its toolbar and the hidden tab bar.
        if isEditing { setEditing(false, animated: false) }
        comeForward()
        app.prepareNovel(id)
        navigation?.push(.novel(id: id, title: app.inLibrary(id)?.title ?? ""))
        // The chapter it is about came out since the list was fetched, however lately that was.
        let app = self.app
        Task { await app.loadNovel(id, force: true) }
    }

    /// The Library tab shows, from whichever tab was showing.
    private func comeForward() {
        if let navigation, let tabs = RootTabBarController.current, tabs.selectedViewController !== navigation {
            tabs.selectedViewController = navigation
        }
    }

    /// A notification about an answer was tapped.
    private func openRequestedAnswer() {
        guard let event = app.openAnswerFromPush, let navigation else { return }
        // At a cold start the books are still on their way: this runs again when they are here.
        if event.publicationId != nil, app.publications.isEmpty, !app.publicationsLoaded { return }
        app.openAnswerFromPush = nil
        let app = self.app
        Task { await app.api.live.received(event) }
        switch event.type {
        case "ask_library" where app.shelves.shows(.libraryAsk):
            let session = app.shelves.libraryAsk
            session.focus = event.id
            Task { await session.load() }
            guard !AnswersOnScreen.shows(event.type) else { return }
            comeForward()
            // Once the tab is on screen: a sheet can't open from one that isn't.
            DispatchQueue.main.async {
                navigation.presentSheet(BookFindView(session: app.shelves.find, openPassage: { BookShelvesView.look(in: $0, app: app) }, answers: true) { result in
                    BookShelvesView.look(at: result, app: app)
                })
            }
        case "next_read" where app.shelves.shows(.nextRead):
            guard !AnswersOnScreen.shows(event.type) else { return }
            comeForward()
            DispatchQueue.main.async { [weak self] in
                navigation.presentSheet(NextReadSheet { [weak self] book in self?.openBookPage(book) })
            }
        case "ask", "explain", "lost", "talk", "theory", "afterword":
            guard !AnswersOnScreen.shows(event.type), let id = event.publicationId,
                  let book = app.publications.first(where: { $0.id == id }) else { return }
            app.answerToShow = event
            // The open book shows it over the page.
            if app.bookRequest?.book.id == id { return }
            if ["ask", "explain", "lost"].contains(event.type) || app.bookRequest != nil || app.readerRequest != nil {
                // Asked while reading, so the book is where it is read.
                app.open(book: book)
            } else {
                comeForward()
                openBookPage(book)
            }
        default: break
        }
    }

    private func modelChanged() {
        openRequestedNovel()
        openRequestedAnswer()
        let inputs = currentGridInputs()
        if inputs != gridInputs {
            gridInputs = inputs
            collectionView.collectionViewLayout.invalidateLayout()
        }
        refresh(animated: true)
    }

    private func currentGridInputs() -> [AnyHashable] {
        [app.gridDensity, app.customColumnsPhone, app.customColumnsPad]
    }

    /// The title colour (Display & Theme) for covers, and the page background. True if either changed.
    @discardableResult
    private func readAppearance() -> Bool {
        let title = defaults.string(forKey: "app.color.novelTitle") ?? ""
        let background = defaults.string(forKey: "app.color.background") ?? ""
        let key = title + "|" + background
        guard key != appearanceKey else { return false }
        appearanceKey = key
        titleColor = UIColor(hexString: title)
        view.backgroundColor = UIColor(hexString: background) ?? .systemBackground
        return true
    }

    private func saveNovelQuery(old: NovelShelfQuery) {
        let new = novelQuery
        if new.sort != old.sort { defaults.set(new.sort.rawValue, forKey: Keys.sort) }
        if new.oldestFirst != old.oldestFirst { defaults.set(new.oldestFirst, forKey: Keys.oldestFirst) }
        if new.update != old.update { defaults.set(new.update.rawValue, forKey: Keys.update) }
        if new.status != old.status { defaults.set(new.status.rawValue, forKey: Keys.status) }
        if new.source != old.source { defaults.set(new.source, forKey: Keys.source) }
        if new.downloadedOnly != old.downloadedOnly { defaults.set(new.downloadedOnly, forKey: Keys.downloaded) }
        if new.sourceExclude != old.sourceExclude { defaults.set(new.sourceExclude, forKey: Keys.sourceExclude) }
        if new.categoryFilters != old.categoryFilters {
            defaults.set(NovelShelfQuery.encodeFilters(new.categoryFilters), forKey: Keys.categories)
        }
    }

    private func saveBookQuery(old: BookShelfQuery) {
        let new = bookQuery
        if new.sort != old.sort { defaults.set(new.sort.rawValue, forKey: Keys.bookSort) }
        if new.reversed != old.reversed { defaults.set(new.reversed, forKey: Keys.bookReversed) }
        if new.view != old.view { defaults.set(new.view.rawValue, forKey: Keys.bookView) }
        if new.source != old.source { defaults.set(new.source, forKey: Keys.bookSource) }
        if new.downloadedOnly != old.downloadedOnly { defaults.set(new.downloadedOnly, forKey: Keys.bookDownloaded) }
    }

    // MARK: Refreshing

    /// Brings everything on screen up to date. Each list is worked out again only if its inputs changed,
    /// and the grid applies only what differs.
    private func refresh(animated: Bool) {
        guard isViewLoaded else { return }
        let configured = app.credentials.isComplete
        collectionView.isHidden = !configured
        if configured {
            // A category that no longer exists (deleted, or another server's) falls back to all novels.
            if let category = novelQuery.category, category != NovelShelfQuery.uncategorized || app.categories.isEmpty,
               !app.categories.contains(where: { $0.id == category }) {
                novelQuery.category = nil
            }
            updateNovels()
            updateBooks()
            // The header first: sized after the grid, a shelf switch drew the new covers under the
            // old header's height and then moved them all down to the new one (seen as a flash).
            header?.configure(headerContent())
            updateHeaderHeight()
            apply(currentSections(), animated: animated)
        }
        updateEmptyState()
        updateBarItems()
        updateMoreButton()
        if isEditing { updateSelectionUI() }
    }

    private func updateNovels() {
        if app.downloads.revision != downloadRevision {
            downloadRevision = app.downloads.revision
            downloaded = Set(app.store.downloadIndex().values.map(\.novelId))
        }
        // A download changes the list only where it is about downloads.
        let here = novelQuery.downloadedOnly ? downloaded : []
        let inputs = NovelInputs(library: app.library, query: novelQuery, sources: app.sourceNames, downloaded: here)
        guard inputs != novelInputs else { return }
        novelInputs = inputs
        PerfProbe.shared.begin("library.update")
        let query = novelQuery, library = app.library, names = app.sourceNames
        novels = PerfProbe.shared.measure("library.compute") { query.apply(to: library, sourceNames: names, downloaded: here) }
        // Ends once the main thread is free again: the cost of the grid taking the change.
        DispatchQueue.main.async { PerfProbe.shared.end("library.update") }
    }

    private func updateBooks() {
        let here = bookQuery.downloadedOnly ? Set(app.books.installed.keys) : []
        let inputs = BookInputs(books: app.publications, query: bookQuery, downloaded: here)
        guard inputs != bookInputs else { return }
        bookInputs = inputs
        let shelves = bookQuery.groups(app.publications, downloaded: here)
        bookGroups = shelves.groups
        looseBooks = shelves.loose
    }

    private func currentSections() -> [CoverGridSection] {
        switch shelf {
        case .novels:
            return [CoverGridSection(title: "", items: novels.map(novelItem))]
        case .books:
            let installed = app.books.installed
            let groups = bookGroups.map { group in
                CoverGridSection(title: group.title, items: group.books.map { bookItem($0, offline: installed[$0.id] != nil) })
            }
            // One section at least, so the header row shows over an empty shelf.
            return groups.isEmpty ? [CoverGridSection(title: "", items: [])] : groups
        }
    }

    private func novelItem(_ novel: LibraryNovel) -> CoverGridItem {
        let blurred: Bool
        switch novel.nsfwCoverMode {
        case .blur: blurred = true
        case .show: blurred = false
        default: blurred = (novel.nsfwCover ?? false) && app.blurNsfwCovers
        }
        let detail = [app.sourceName(novel.source), novel.status?.capitalized].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: CoverRules.separator)
        return CoverGridItem(key: "novel:" + novel.id, id: novel.id, title: novel.title, detail: detail, cover: novel.cover,
                             blurred: blurred, badge: novel.unreadCount, offline: downloaded.contains(novel.id),
                             accessibilityId: "library.novel.\(novel.id)")
    }

    private func bookItem(_ book: Publication, offline: Bool) -> CoverGridItem {
        let status = book.finished == true ? "Finished" : book.totalProgression.map { "\(Int(($0 * 100).rounded()))%" } ?? "New"
        let detail = [book.author, status].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: CoverRules.separator)
        return CoverGridItem(key: "book:" + book.id, id: book.id, title: book.title, detail: detail, status: status, cover: book.cover,
                             offline: offline, progress: book.totalProgression.map { min(1, max(0, $0)) },
                             finished: book.finished == true, accessibilityId: "book.\(book.id)")
    }

    /// Applies only what changed: a new order as a snapshot, changed contents as reconfigures.
    /// `reload` redraws every cell (a layout or colour change).
    private func apply(_ next: [CoverGridSection], animated: Bool = false, reload: Bool = false) {
        // Each item once: the data source stops the app on a repeated one (a server listing a book
        // twice, or in two series). The first place it appears is kept.
        var seen = Set<String>()
        let next = next.map { section in
            var section = section
            section.items = section.items.filter { seen.insert($0.key).inserted }
            return section
        }
        guard let dataSource, next != sections || reload else { return }
        let started = CFAbsoluteTimeGetCurrent()
        var changed: [String] = []
        var map: [String: CoverGridItem] = [:]
        for section in next {
            for item in section.items {
                if let old = items[item.key], old != item { changed.append(item.key) }
                map[item.key] = item
            }
        }
        items = map
        let structureChanged = next.map { [$0.title] + $0.items.map(\.key) } != sections.map { [$0.title] + $0.items.map(\.key) }
        sections = next
        var snapshot = dataSource.snapshot()
        if structureChanged {
            snapshot = NSDiffableDataSourceSnapshot<String, String>()
            for (index, section) in next.enumerated() {
                let id = "\(index)|\(section.title)"
                snapshot.appendSections([id])
                snapshot.appendItems(section.items.map(\.key), toSection: id)
            }
        }
        if reload {
            dataSource.applySnapshotUsingReloadData(snapshot)
        } else {
            let existing = Set(snapshot.itemIdentifiers)
            let toReconfigure = changed.filter(existing.contains)
            if !toReconfigure.isEmpty { snapshot.reconfigureItems(toReconfigure) }
            if structureChanged || !toReconfigure.isEmpty {
                // Covers slide to their new places on a sort, filter or search, as in Aidoku.
                dataSource.apply(snapshot, animatingDifferences: animated && view.window != nil)
            }
        }
        PerfProbe.shared.record("grid.apply", CFAbsoluteTimeGetCurrent() - started)
        if !next.isEmpty { settleAtTop() }
    }

    /// Set by the first drag: after it the grid stays wherever the reader leaves it.
    private var readerScrolled = false
    /// The search field's height when fully out, as seen; what a part-folded field lacks.
    private var openFieldHeight: CGFloat = 0
    /// iPad: the bar's height with its large title out, as seen; the same whichever way it is held, and
    /// another in a narrow window.
    private var openBarHeight: CGFloat = 0
    private var openBarClass = UIUserInterfaceSizeClass.unspecified

    private func noteBar() -> CGFloat {
        let bar = navigationController?.navigationBar.bounds.height ?? 0
        if openBarClass != traitCollection.horizontalSizeClass { (openBarClass, openBarHeight) = (traitCollection.horizontalSizeClass, 0) }
        openBarHeight = max(openBarHeight, bar)
        return bar
    }

    /// Rests the grid at its true top, with the large title and the search field out, as a tap
    /// on the status bar would. Measured on the simulator: the space above the grid grows after
    /// its first layout (174 against 132), leaving the grid 42 points down, the shelf picker
    /// under the bar and the search field folded away. Repeated because unfolding the search
    /// field grows that space again.
    /// Until then, any move UIKit makes to the grid is answered by settling it at its top again.
    private var settleUntil: Date?
    private var settling = false
    private var holdForced = false

    private var holding: Bool {
        guard let settleUntil, Date() < settleUntil else { return false }
        return (holdForced || !readerScrolled) && !collectionView.isTracking
    }

    /// Keeps the grid at its top for a moment, through UIKit's later layout passes.
    private func holdAtTop(force: Bool = false) {
        guard force || !readerScrolled else { return }
        // A shelf just switched to is still put at its very top as its header grows.
        let forced = force || (holding && holdForced)
        settleUntil = Date().addingTimeInterval(0.8)
        holdForced = forced
        settleNow(force: forced)
        settleAtTop(force: forced)
    }

    /// Settles now and once more after this turn of the run loop.
    private func settleAtTop(force: Bool = false) {
        guard force || !readerScrolled else { return }
        settleNow(force: force)
        DispatchQueue.main.async { [weak self] in self?.settleNow(force: force) }
    }

    /// Puts the grid at its top in this pass (no frame drawn in between). Not re-entered: the
    /// layout it forces runs viewDidLayoutSubviews and scrollViewDidScroll again.
    private func settleNow(force: Bool = false) {
        guard !settling, force || !readerScrolled, view.window != nil, !collectionView.isTracking else { return }
        settling = true
        defer { settling = false }
        do {
            for _ in 0..<3 {
                // A folded search field opens as the grid is pulled past its top by the field's
                // height, as a pull by hand does; measured, a grid set just at its top left it folded.
                // Whatever part of it is still folded: on a phone it opened half folded, which a
                // check for a fully folded field missed.
                var top = -self.collectionView.adjustedContentInset.top
                // An iPad's field is in the row of buttons and folds nothing: pulled for it, the shelf
                // switched to rested 20 points low. There it is the large title that can be folded away.
                if self.app.isPad, self.navigationItem.searchBarPlacement != .stacked {
                    let bar = self.noteBar()
                    if force, self.navigationItem.searchController?.isActive != true, self.openBarHeight - bar > 4 { top -= self.openBarHeight - bar }
                } else if let field = self.navigationItem.searchController?.searchBar {
                    self.openFieldHeight = max(self.openFieldHeight, field.bounds.height)
                    // The larger of the tallest seen and the field's own size: at first launch the
                    // tallest seen may be the half-folded one.
                    let full = max(self.openFieldHeight,
                                   field.sizeThatFits(CGSize(width: self.view.bounds.width, height: .greatestFiniteMagnitude)).height)
                    let folded = full - field.bounds.height
                    if folded > 4 { top -= folded }
                }
                guard self.collectionView.contentOffset.y != top else { break }
                self.collectionView.setContentOffset(CGPoint(x: 0, y: top), animated: false)
                self.navigationController?.view.layoutIfNeeded()
            }
            self.updateMetricsProbe()
        }
    }

    private func headerContent() -> LibraryHeaderView.Content {
        let note: String? = {
            guard shelf == .books, bookQuery.view == .series, looseBooks > 0 else { return nil }
            return "\(looseBooks) standalone \(looseBooks == 1 ? "book is" : "books are") not in a series. "
                + "Choose All Books under View As to see \(looseBooks == 1 ? "it" : "them")."
        }()
        return LibraryHeaderView.Content(shelf: shelf, category: shelf == .novels && !app.categories.isEmpty ? categoryTitle : nil,
                                         pill: DownloadPill(place: app.downloads.place, waiting: app.downloads.waiting, books: app.books.coming),
                                         // Only once a fetch has failed: while the first fetch runs, the saved copy is just a head start.
                                         offline: app.showingCachedLibrary && app.libraryError != nil, note: note, shelves: shelvesHeight())
    }

    private var categoryTitle: String {
        guard let category = novelQuery.category else { return "All Novels" }
        if category == NovelShelfQuery.uncategorized { return "Uncategorized" }
        return app.categories.first { $0.id == category }?.name ?? "All Novels"
    }

    private func updateEmptyState() {
        var spinning = false
        defer { if spinning { spinner.startAnimating() } else { spinner.stopAnimating() } }
        guard app.credentials.isComplete else {
            emptyView.show(image: "server.rack", title: "Connect to your server",
                           text: "Add the server address and API key to see your library.",
                           actions: [.init(title: "Open Connection Settings", id: "library.connect", prominent: true) { [weak self] in
                               self?.navigation?.push(.connection)
                           }])
            return
        }
        switch shelf {
        case .novels:
            let filtered = novelQuery.activeFilters > 0 || novelQuery.category != nil
            if !app.libraryLoaded && app.library.isEmpty {
                spinning = true
                emptyView.hide()
            } else if app.library.isEmpty {
                let failed = app.libraryError != nil
                emptyView.show(image: "books.vertical", title: failed ? "Couldn't load your library" : "Your library is empty",
                               text: app.libraryError ?? "Find something in Browse and add it to your library.",
                               actions: failed ? [.init(title: "Try Again") { [weak self] in Task { await self?.app.loadLibrary() } }] : [])
            } else if novels.isEmpty && !novelQuery.text.isEmpty {
                showNoResults(novelQuery.text)
            } else if novels.isEmpty && filtered {
                // The library has novels, but the filters or the category hide them all.
                var actions: [EmptyStateView.Action] = []
                if novelQuery.activeFilters > 0 {
                    actions.append(.init(title: "Clear Filters") { [weak self] in self?.novelQuery.clearFilters(); self?.refresh(animated: true) })
                }
                if novelQuery.category != nil {
                    actions.append(.init(title: "Show All Novels") { [weak self] in self?.selectCategory(nil) })
                }
                emptyView.show(image: "line.3.horizontal.decrease.circle", title: "No Matches",
                               text: novelQuery.category != nil && novelQuery.activeFilters == 0 ? "No novels in this category."
                                   : novelQuery.downloadedOnly && novelQuery.activeFilters == 1 ? "No chapters of these novels are on this device."
                                   : "No novels match the current filters.",
                               actions: actions)
            } else {
                emptyView.hide()
            }
        case .books:
            if !app.publicationsLoaded && app.publications.isEmpty {
                spinning = true
                emptyView.hide()
            } else if app.publications.isEmpty {
                let failed = app.publicationsError != nil
                emptyView.show(image: "book.closed", title: failed ? "Couldn't load books" : "No books",
                               text: app.publicationsError ?? "Books imported on the server appear here.",
                               actions: failed ? [.init(title: "Try Again") { [weak self] in Task { await self?.app.loadPublications(force: true) } }] : [])
            } else if bookGroups.allSatisfy(\.books.isEmpty) && !bookQuery.text.isEmpty {
                showNoResults(bookQuery.text)
            } else if bookGroups.allSatisfy(\.books.isEmpty) && bookQuery.activeFilters > 0 {
                // The chosen source has no books left, or none is downloaded: the filter is remembered, so say so.
                emptyView.show(image: "line.3.horizontal.decrease.circle", title: "No Matches",
                               text: bookQuery.source.isEmpty ? "No books are on this device." : "No books match the current filter.",
                               actions: [.init(title: "Clear Filters") { [weak self] in self?.bookQuery.clearFilters(); self?.refresh(animated: true) }])
            } else {
                emptyView.hide()
            }
        }
    }

    private func showNoResults(_ text: String) {
        emptyView.show(image: "magnifyingglass", title: "No Results for “\(text)”",
                       text: "Check the spelling or try a new search.", actions: [])
    }

    // MARK: Bars

    private func updateBarItems() {
        guard app.credentials.isComplete else {
            navigationItem.leftBarButtonItem = nil
            if navigationItem.rightBarButtonItems?.isEmpty == false { navigationItem.rightBarButtonItems = [] }
            return
        }
        if isEditing {
            if navigationItem.leftBarButtonItem !== selectAllItem { navigationItem.leftBarButtonItem = selectAllItem }
            if navigationItem.rightBarButtonItems != [doneItem] { navigationItem.rightBarButtonItems = [doneItem] }
        } else {
            if navigationItem.leftBarButtonItem != nil { navigationItem.leftBarButtonItem = nil }
            if navigationItem.rightBarButtonItems != [moreItem] { navigationItem.rightBarButtonItems = [moreItem] }
        }
    }

    private var lastFiltering: Bool?

    /// On iOS 26 the More button turns into a filter glyph while filters are on, as Aidoku's does.
    private func updateMoreButton() {
        let filtering = shelf == .novels ? novelQuery.activeFilters > 0 : bookQuery.activeFilters > 0
        if #available(iOS 26.0, *) {
            guard moreItem.isSelected != filtering else { return }
            moreItem.isSelected = filtering
            moreItem.image = filtering
                ? UIImage(systemName: "line.3.horizontal.decrease")?.withTintColor(.white, renderingMode: .alwaysOriginal)
                : UIImage(systemName: "ellipsis")
        } else {
            // Only on a change: resetting it while the Filter menu is held open can close the menu.
            guard filtering != lastFiltering else { return }
            lastFiltering = filtering
            moreItem.image = UIImage(systemName: filtering ? "ellipsis.circle.fill" : "ellipsis.circle")
        }
    }

    // MARK: Shelves and categories

    /// From the iPad's sidebar (see PadTabs).
    func show(_ new: LibraryShelf) {
        guard isViewLoaded else { shelf = new; return }
        guard new != shelf else { return }
        switchShelf(to: new)
        // Not on show yet: at its top once it is, wherever the other shelf had been left.
        if view.window == nil { leftAtTop = true }
    }

    /// The sidebar has gone, and the bar of tabs is back over the grid: one put at its top and not moved
    /// since is put there again.
    func sidebarMoved() {
        if holdForced, settleUntil != nil, view.window != nil { holdAtTop(force: true) }
    }

    private func switchShelf(to new: LibraryShelf) {
        guard new != shelf else { return }
        // Selecting belongs to the novels shelf; leaving it ends the selection.
        if isEditing { setEditing(false, animated: true) }
        // As it is before the covers go: with none, the bar folds its title.
        if app.isPad, navigationItem.searchBarPlacement != .stacked { _ = noteBar() }
        shelf = new
        let key = "shelf.\(new == .novels ? "novels" : "books")"
        PerfProbe.shared.begin(key)
        refresh(animated: false)
        // The other shelf opens at its top, with the title, search field and picker out.
        holdAtTop(force: true)
        DispatchQueue.main.async { PerfProbe.shared.end(key) }
    }

    private func selectCategory(_ category: Int?) {
        guard category != novelQuery.category else { return }
        novelQuery.category = category
        refresh(animated: true)
    }

    /// The header row's menu: all novels and the uncategorized ones, then each category.
    private func categoryMenuElements() -> [UIMenuElement] {
        let current = novelQuery.category
        var top: [UIMenuElement] = [UIAction(title: "All Novels", image: UIImage(systemName: "books.vertical"), state: current == nil ? .on : .off) { [weak self] _ in
            self?.selectCategory(nil)
        }]
        if app.library.contains(where: { ($0.categoryIds ?? []).isEmpty }) {
            let id = NovelShelfQuery.uncategorized
            top.append(UIAction(title: "Uncategorized", image: UIImage(systemName: "tray"), state: current == id ? .on : .off) { [weak self] _ in
                self?.selectCategory(id)
            })
        }
        let categories = app.categories.map { category in
            UIAction(title: category.name, image: UIImage(systemName: "folder"), state: current == category.id ? .on : .off) { [weak self] _ in
                self?.selectCategory(category.id)
            } as UIMenuElement
        }
        return [UIMenu(options: .displayInline, children: top), UIMenu(title: "Categories", options: .displayInline, children: categories)]
    }

    // MARK: More menu

    private func moreMenuElements() -> [UIMenuElement] {
        var elements: [UIMenuElement] = []
        if shelf == .novels {
            let select = UIAction(title: "Select", image: UIImage(systemName: "checkmark.circle"),
                                  identifier: UIAction.Identifier("library.select")) { [weak self] _ in
                self?.setEditing(true, animated: true)
            }
            elements.append(UIMenu(options: .displayInline, children: [select]))
        }
        elements.append(UIMenu(options: .displayInline, children: layoutElements()))
        if shelf == .novels {
            var children: [UIMenuElement] = [novelSortMenu(), filterMenu()]
            if novelQuery.activeFilters > 0 {
                children.append(UIAction(title: "Clear Filters", image: UIImage(systemName: "xmark.circle"), attributes: .destructive) { [weak self] _ in
                    self?.novelQuery.clearFilters()
                    self?.refresh(animated: true)
                })
            }
            elements.append(UIMenu(options: .displayInline, children: children))
        } else {
            var children: [UIMenuElement] = [bookSortMenu(), bookViewMenu(), bookSourceMenu(),
                                             downloadedAction(bookQuery.downloadedOnly) { [weak self] in
                                                 self?.bookQuery.downloadedOnly.toggle()
                                                 self?.refresh(animated: true)
                                                 self?.refreshOpenMenu()
                                             }]
            if bookQuery.activeFilters > 0 {
                children.append(UIAction(title: "Clear Filters", image: UIImage(systemName: "xmark.circle"), attributes: .destructive) { [weak self] _ in
                    self?.bookQuery.clearFilters()
                    self?.refresh(animated: true)
                })
            }
            elements.append(UIMenu(options: .displayInline, children: children))
        }
        return elements
    }

    private func layoutElements() -> [UIMenuElement] {
        var elements: [UIMenuElement] = [
            UIAction(title: "Grid", image: UIImage(systemName: "square.grid.2x2"), state: usesList ? .off : .on) { [weak self] _ in
                self?.setLayout(list: false)
            },
            UIAction(title: "List", image: UIImage(systemName: "list.bullet"), state: usesList ? .on : .off) { [weak self] _ in
                self?.setLayout(list: true)
            },
        ]
        if !usesList {
            let sizes = AppModel.GridDensity.allCases.map { density in
                UIAction(title: density.rawValue, state: app.gridDensity == density ? .on : .off) { [weak self] _ in
                    self?.app.gridDensity = density
                } as UIMenuElement
            }
            elements.append(UIMenu(title: "Grid Size", subtitle: app.gridDensity.rawValue, image: UIImage(systemName: "square.grid.3x3"), children: sizes))
        }
        return elements
    }

    private func setLayout(list: Bool) {
        guard list != usesList else { return }
        usesList = list
        collectionView.collectionViewLayout.invalidateLayout()
        apply(sections, reload: true)
    }

    /// The sort's direction, named for what is being sorted. Each shelf has its own.
    private func directionElements(_ names: (String, String), reversed: Bool, choose: @escaping (Bool) -> Void) -> UIMenu {
        UIMenu(options: .displayInline, children: [false, true].map { oldest in
            UIAction(title: oldest ? names.1 : names.0, state: reversed == oldest ? .on : .off) { [weak self] _ in
                choose(oldest)
                self?.refresh(animated: true)
            } as UIMenuElement
        })
    }

    private func novelSortMenu() -> UIMenu {
        let methods = NovelShelfQuery.Sort.allCases.map { sort in
            UIAction(title: sort.rawValue, state: novelQuery.sort == sort ? .on : .off) { [weak self] _ in
                self?.novelQuery.sort = sort
                self?.refresh(animated: true)
            } as UIMenuElement
        }
        return UIMenu(title: "Sort By", subtitle: novelQuery.sort.rawValue, image: UIImage(systemName: "arrow.up.arrow.down"),
                      identifier: UIMenu.Identifier("library.sort"),
                      children: [UIMenu(options: .displayInline, children: methods), directionElements(novelQuery.sort.directions, reversed: novelQuery.oldestFirst) { [weak self] in
                          self?.novelQuery.oldestFirst = $0
                      }])
    }

    /// Only what is on this device, on either shelf.
    private func downloadedAction(_ on: Bool, change: @escaping () -> Void) -> UIAction {
        UIAction(title: "Downloaded", image: UIImage(systemName: "arrow.down.circle"), identifier: UIAction.Identifier("library.filter.downloaded"),
                 attributes: .keepsMenuPresented, state: on ? .on : .off) { _ in change() }
    }

    /// Filters keep the menu open while they are chosen, as in Aidoku; the open menu is redrawn
    /// after each so its checkmarks follow.
    private func filterMenu() -> UIMenu {
        var names: [String] = []
        if novelQuery.update != .all { names.append(novelQuery.update.rawValue) }
        if novelQuery.status != .any { names.append(novelQuery.status.rawValue) }
        if novelQuery.downloadedOnly { names.append("Downloaded") }
        if !novelQuery.source.isEmpty { names.append(novelQuery.sourceExclude ? "Not \(app.sourceName(novelQuery.source))" : app.sourceName(novelQuery.source)) }
        if !novelQuery.categoryFilters.isEmpty { names.append("Categories") }
        let chapters = [NovelShelfQuery.UpdateFilter.updates, .caughtUp].map { filter in
            UIAction(title: filter.rawValue, image: UIImage(systemName: filter == .updates ? "circle.badge" : "checkmark.circle"),
                     attributes: .keepsMenuPresented, state: novelQuery.update == filter ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.changeFilter { $0.update = $0.update == filter ? .all : filter }
            } as UIMenuElement
        }
        let status = [NovelShelfQuery.StatusFilter.completed, .ongoing].map { filter in
            UIAction(title: filter.rawValue, image: UIImage(systemName: filter == .completed ? "flag.checkered" : "clock"),
                     attributes: .keepsMenuPresented, state: novelQuery.status == filter ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.changeFilter { $0.status = $0.status == filter ? .any : filter }
            } as UIMenuElement
        }
        return UIMenu(title: "Filter", subtitle: names.isEmpty ? nil : names.joined(separator: ", "),
                      image: UIImage(systemName: "line.3.horizontal.decrease"), identifier: UIMenu.Identifier("library.filter"),
                      children: [UIMenu(title: "Chapters", options: .displayInline, children: chapters),
                                 UIMenu(title: "Status", options: .displayInline, children: status),
                                 UIMenu(title: "On This Device", options: .displayInline, children: [
                                     downloadedAction(novelQuery.downloadedOnly) { [weak self] in self?.changeFilter { $0.downloadedOnly.toggle() } },
                                 ]),
                                 sourceFilterMenu(), categoryFilterMenu()])
    }

    private func sourceFilterMenu() -> UIMenu {
        let sources = Array(Set(app.library.map(\.source))).sorted()
        let choices = [""] + sources
        let items = choices.map { source in
            UIAction(title: source.isEmpty ? "Any Source" : app.sourceName(source), attributes: .keepsMenuPresented,
                     state: novelQuery.source == source ? .on : .off) { [weak self] _ in
                self?.changeFilter { $0.source = source; if source.isEmpty { $0.sourceExclude = false } }
            } as UIMenuElement
        }
        let exclude = UIAction(title: "Exclude This Source", attributes: novelQuery.source.isEmpty ? [.disabled] : [.keepsMenuPresented],
                               state: novelQuery.sourceExclude ? .on : .off) { [weak self] _ in
            self?.changeFilter { $0.sourceExclude.toggle() }
        }
        let subtitle = novelQuery.source.isEmpty ? nil : (novelQuery.sourceExclude ? "Not \(app.sourceName(novelQuery.source))" : app.sourceName(novelQuery.source))
        return UIMenu(title: "Source", subtitle: subtitle, image: UIImage(systemName: "globe"),
                      children: [UIMenu(options: .displayInline, children: items), UIMenu(options: .displayInline, children: [exclude])])
    }

    /// Each category is in (a check), out (a dash) or either, a tap moving it along.
    private func categoryFilterMenu() -> UIMenu {
        let filters = novelQuery.categoryFilters
        func state(_ id: Int) -> UIMenuElement.State { filters[id] == 1 ? .on : filters[id] == -1 ? .mixed : .off }
        let choices = [(NovelShelfQuery.uncategorized, "Uncategorized")] + app.categories.map { ($0.id, $0.name) }
        let items = choices.map { id, name in
            UIAction(title: name, attributes: .keepsMenuPresented, state: state(id)) { [weak self] _ in
                self?.changeFilter { $0.cycleCategoryFilter(id) }
            } as UIMenuElement
        }
        return UIMenu(title: "Categories", subtitle: filters.isEmpty ? nil : "\(filters.count) set", image: UIImage(systemName: "folder"), children: items)
    }

    private func changeFilter(_ change: (inout NovelShelfQuery) -> Void) {
        change(&novelQuery)
        refresh(animated: true)
        refreshOpenMenu()
    }

    /// Redraws the More menu while it stays open, so a filter's checkmark shows at once. Public API
    /// only: the bar button's menu interaction is found in the navigation bar's views; if it isn't,
    /// the menu shows the change the next time it opens.
    private func refreshOpenMenu() {
        guard let bar = navigationController?.navigationBar else { return }
        var views: [UIView] = [bar]
        while let view = views.popLast() {
            for case let interaction as UIContextMenuInteraction in view.interactions {
                interaction.updateVisibleMenu { [weak self] menu in
                    guard let self else { return menu }
                    switch menu.title {
                    case "Filter": return self.filterMenu()
                    case "Source": return self.sourceFilterMenu()
                    case "Categories": return self.categoryFilterMenu()
                    // The More menu itself, with the Filter submenu open inside it.
                    case _ where menu.identifier == Self.moreMenuID: return menu.replacingChildren(self.moreMenuElements())
                    default: return menu
                    }
                }
            }
            views.append(contentsOf: view.subviews)
        }
    }

    private func bookSortMenu() -> UIMenu {
        let methods = BookShelfQuery.Sort.allCases.map { sort in
            UIAction(title: sort.rawValue, state: bookQuery.sort == sort ? .on : .off) { [weak self] _ in
                self?.bookQuery.sort = sort
                self?.refresh(animated: true)
            } as UIMenuElement
        }
        return UIMenu(title: "Sort By", subtitle: bookQuery.sort.rawValue, image: UIImage(systemName: "arrow.up.arrow.down"),
                      identifier: UIMenu.Identifier("library.sort"),
                      children: [UIMenu(options: .displayInline, children: methods), directionElements(bookQuery.sort.directions, reversed: bookQuery.reversed) { [weak self] in
                          self?.bookQuery.reversed = $0
                      }])
    }

    private func bookViewMenu() -> UIMenu {
        let views = BookShelfQuery.ViewAs.allCases.map { view in
            UIAction(title: view.rawValue, state: bookQuery.view == view ? .on : .off) { [weak self] _ in
                self?.bookQuery.view = view
                self?.refresh(animated: true)
            } as UIMenuElement
        }
        return UIMenu(title: "View As", subtitle: bookQuery.view.rawValue, image: UIImage(systemName: "rectangle.stack"),
                      identifier: UIMenu.Identifier("books.view"), children: views)
    }

    private func bookSourceMenu() -> UIMenu {
        let choices = [""] + BookShelfQuery.sources(app.publications)
        let items = choices.map { source in
            UIAction(title: source.isEmpty ? "Any Source" : source, state: bookQuery.source == source ? .on : .off) { [weak self] _ in
                self?.bookQuery.source = source
                self?.refresh(animated: true)
            } as UIMenuElement
        }
        return UIMenu(title: "Source", subtitle: bookQuery.source.isEmpty ? nil : bookQuery.source, image: UIImage(systemName: "globe"),
                      children: items)
    }

    // MARK: Selecting

    override func setEditing(_ editing: Bool, animated: Bool) {
        guard editing != isEditing else { return }
        super.setEditing(editing, animated: animated)
        if !editing {
            for path in collectionView.indexPathsForSelectedItems ?? [] { collectionView.deselectItem(at: path, animated: false) }
        }
        collectionView.isEditing = editing
        for cell in collectionView.visibleCells {
            (cell as? CoverCell)?.setEditing(editing, animated: animated)
            (cell as? CoverListCell)?.setEditing(editing, animated: animated)
        }
        updateBarItems()
        updateSelectionUI()
        // The toolbar of actions takes the tab bar's place, as in Photos and Files.
        navigationController?.setToolbarHidden(!editing, animated: animated)
        navigation?.setTabBarHidden(editing)
    }

    @objc private func endSelecting() { setEditing(false, animated: true) }

    /// The novels selected, in grid order.
    private var selectedNovelIds: [String] {
        (collectionView.indexPathsForSelectedItems ?? []).sorted().compactMap { path in
            dataSource.itemIdentifier(for: path).flatMap { items[$0]?.id }
        }
    }

    /// Select All covers what is on show, up to the 500 the server takes at once.
    private var selectableKeys: [String] { Array(dataSource.snapshot().itemIdentifiers.prefix(500)) }

    private var allSelected: Bool {
        let count = collectionView.indexPathsForSelectedItems?.count ?? 0
        return count > 0 && count >= selectableKeys.count
    }

    @objc private func toggleSelectAll() {
        let select = !allSelected
        for path in collectionView.indexPathsForSelectedItems ?? [] { collectionView.deselectItem(at: path, animated: false) }
        if select {
            for key in selectableKeys {
                if let path = dataSource.indexPath(for: key) { collectionView.selectItem(at: path, animated: false, scrollPosition: []) }
            }
        }
        updateSelectionUI()
    }

    /// That there can be no more was said for this selection.
    private var saidLimit = false

    private func updateSelectionUI() {
        let count = collectionView.indexPathsForSelectedItems?.count ?? 0
        if count < 500 { saidLimit = false }
        countLabel.text = "\(count) selected"
        countLabel.sizeToFit()
        removeItem.isEnabled = count > 0
        actionsItem.isEnabled = count > 0
        selectAllItem.title = allSelected ? "Deselect All" : "Select All"
    }

    // MARK: Bulk actions

    private func bulkMenuElements() -> [UIMenuElement] {
        let ids = selectedNovelIds
        let chosen = Set(ids)
        let picked = app.library.filter { chosen.contains($0.id) }
        let mark: [UIMenuElement] = [
            UIAction(title: "Mark Read", image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in self?.markAll(ids, read: true) },
            UIAction(title: "Mark Unread", image: UIImage(systemName: "circle")) { [weak self] _ in self?.markAll(ids, read: false) },
        ]
        // Each switch is offered only where it would change something.
        var settings: [UIMenuElement] = [UIAction(title: "Edit Categories", image: UIImage(systemName: "folder")) { [weak self] _ in
            self?.navigation?.presentSheet(CategoryPicker(target: .bulk(ids)), detents: [.medium(), .large()], small: true)
        }]
        if picked.contains(where: { !$0.notifyNewChapters }) {
            settings.append(UIAction(title: "Notifications On", image: UIImage(systemName: "bell")) { [weak self] _ in
                self?.bulk(.init(action: "notify", novelIds: ids, enabled: true))
            })
        }
        if picked.contains(where: \.notifyNewChapters) {
            settings.append(UIAction(title: "Notifications Off", image: UIImage(systemName: "bell.slash")) { [weak self] _ in
                self?.bulk(.init(action: "notify", novelIds: ids, enabled: false))
            })
        }
        if picked.contains(where: { !$0.autoDownloadNewChapters }) {
            settings.append(UIAction(title: "Server Auto-Download On", image: UIImage(systemName: "arrow.down.circle")) { [weak self] _ in
                self?.bulk(.init(action: "autodownload", novelIds: ids, enabled: true))
            })
        }
        if picked.contains(where: \.autoDownloadNewChapters) {
            settings.append(UIAction(title: "Server Auto-Download Off", image: UIImage(systemName: "arrow.down.circle.dotted")) { [weak self] _ in
                self?.bulk(.init(action: "autodownload", novelIds: ids, enabled: false))
            })
        }
        if picked.contains(where: { !app.isKept($0.id) }) {
            settings.append(UIAction(title: "Keep Next \(app.keptCount) on This Device", image: UIImage(systemName: "ipad.and.arrow.forward")) { [weak self] _ in
                self?.keepNext(ids)
            })
        }
        if picked.contains(where: { app.isKept($0.id) }) {
            settings.append(UIAction(title: "Stop Keeping on This Device", image: UIImage(systemName: "xmark.circle")) { [weak self] _ in
                self?.app.setKept(ids, false)
                self?.endSelecting()
            })
        }
        // Before a trip: one choice for all of them.
        let device = UIMenu(title: "Download to This Device", image: UIImage(systemName: "arrow.down.circle"), children: [
            UIAction(title: "Next 10 Chapters of Each") { [weak self] _ in self?.download(ids, ahead: 10) },
            UIAction(title: "Next 25 Chapters of Each") { [weak self] _ in self?.download(ids, ahead: 25) },
            UIAction(title: "All Unread Chapters") { [weak self] _ in self?.download(ids, ahead: .max) },
        ])
        let cache = UIMenu(title: "Cache on Server", image: UIImage(systemName: "externaldrive"), children: [
            UIAction(title: "Next 10 Chapters") { [weak self] _ in self?.bulk(.init(action: "download", novelIds: ids, mode: "next_N", count: 10)) },
            UIAction(title: "Next 25 Chapters") { [weak self] _ in self?.bulk(.init(action: "download", novelIds: ids, mode: "next_N", count: 25)) },
            UIAction(title: "All Unread Chapters") { [weak self] _ in self?.bulk(.init(action: "download", novelIds: ids, mode: "all_unread")) },
            UIAction(title: "All Chapters") { [weak self] _ in self?.bulk(.init(action: "download", novelIds: ids, mode: "all")) },
        ])
        let refresh = UIAction(title: "Refresh", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
            self?.bulk(.init(action: "refresh", novelIds: ids))
        }
        let remove = UIAction(title: "Remove from Library", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            guard let self else { return }
            self.confirmBulkRemove(from: self.actionsItem)
        }
        return [UIMenu(options: .displayInline, children: mark), UIMenu(options: .displayInline, children: settings),
                UIMenu(options: .displayInline, children: [device, cache, refresh, remove])]
    }

    @objc private func removeSelected() { confirmBulkRemove(from: removeItem) }

    /// Asks first, in a sheet that points at the button on iPad.
    private func confirmBulkRemove(from item: UIBarButtonItem) {
        let ids = selectedNovelIds
        guard !ids.isEmpty else { return }
        let alert = UIAlertController(title: "Remove \(ids.count) \(ids.count == 1 ? "novel" : "novels") from your Library?",
                                      message: "Reading history and device downloads are kept.", preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "Remove", style: .destructive) { [weak self] _ in self?.bulk(.init(action: "remove", novelIds: ids)) })
        if ids.contains(where: { app.downloadCount(novel: $0) > 0 }) {
            alert.addAction(UIAlertAction(title: "Remove and Delete Downloads", style: .destructive) { [weak self] _ in
                self?.bulk(.init(action: "remove", novelIds: ids), deletingDownloads: true)
            })
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.popoverPresentationController?.sourceItem = item
        presenter.present(alert, animated: true)
    }

    /// Through the read marks' queue, not the server's bulk call: it works offline, and stays in
    /// order with the marks made before and after it.
    private func markAll(_ ids: [String], read: Bool) {
        app.markNovels(ids, read: read)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if isEditing { setEditing(false, animated: true) }
    }

    private func bulk(_ request: LibraryBulkRequest, deletingDownloads: Bool = false) {
        Task {
            do {
                let result = try await app.api.bulk(request)
                let failed = result.failed ?? []
                if request.action == "remove" {
                    let refused = Set(failed.map(\.novelId))
                    app.dropped(request.novelIds.filter { !refused.contains($0) }, deletingDownloads: deletingDownloads)
                }
                await app.loadLibrary()
                if failed.isEmpty {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    if isEditing { setEditing(false, animated: true) }
                    if request.action == "download" || request.action == "refresh" {
                        let count = result.applied ?? request.novelIds.count
                        app.say("Queued on the server for \(count) \(request.novelIds.count == 1 ? "novel" : "novels").")
                    }
                } else {
                    // What failed stays selected, to try again (only in Select mode: outside it a
                    // selected cover would need two taps to open).
                    if isEditing {
                        for path in collectionView.indexPathsForSelectedItems ?? [] { collectionView.deselectItem(at: path, animated: false) }
                        for id in failed.map(\.novelId) {
                            if let path = dataSource.indexPath(for: "novel:" + id) { collectionView.selectItem(at: path, animated: false, scrollPosition: []) }
                        }
                        updateSelectionUI()
                    }
                    app.say("\(failed.count) could not be updated: \(failed.first?.error ?? "")")
                }
            } catch {
                app.say(error.localizedDescription)
            }
        }
    }

    // MARK: Opening

    private func open(_ key: String) {
        guard let item = items[key], let navigation else { return }
        let page: UIViewController
        if key.hasPrefix("novel:") {
            app.prepareNovel(item.id)
            page = navigation.page(for: .novel(id: item.id, title: item.title))
        } else if let book = app.publications.first(where: { $0.id == item.id }) {
            page = navigation.page(for: .book(book))
        } else {
            return
        }
        navigation.zoom(page) { [weak self] in self?.coverInView(key) }
        navigation.pushViewController(page, animated: true)
    }

    private func zoomSource(for key: String) -> UIView? {
        guard let path = dataSource.indexPath(for: key), let cell = collectionView.cellForItem(at: path) else { return nil }
        if let row = cell as? CoverListCell { return row.art }
        return cell.contentView
    }

    /// A reader's zoom source (see ReaderPresenter): the novel's or book's cover, only while the
    /// grid is on screen and the cover is in view.
    func readerZoomSource(novel id: String) -> UIView? { visibleCover("novel:" + id) }
    func readerZoomSource(book id: String) -> UIView? { visibleCover("book:" + id) }

    private func visibleCover(_ key: String) -> UIView? {
        guard isViewLoaded, view.window != nil, let source = coverInView(key), source.window != nil else { return nil }
        return source
    }

    /// For a page of this stack: while it is open the grid itself is in no window, and it still knows what it shows.
    private func coverInView(_ key: String) -> UIView? {
        guard isViewLoaded, let source = zoomSource(for: key), isInView(source) else { return nil }
        return source
    }

    /// A cover of the shelves over the grid, unless its shelf was scrolled on or the book has moved along it.
    private func shelfCover(_ id: String?) -> UIView? {
        guard isViewLoaded, let source = ReaderZoomSources.shared.marked(id), isInView(source) else { return nil }
        return source
    }

    private func isInView(_ source: UIView) -> Bool {
        guard source.isDescendant(of: collectionView) else { return false }
        return collectionView.bounds.intersects(source.convert(source.bounds, to: collectionView))
    }

    @objc private func pulledToRefresh() {
        Task {
            if shelf == .novels { await app.loadLibrary() } else {
                await app.loadPublications(force: true)
                await app.shelves.load(force: true)
            }
            refreshControl.endRefreshing()
        }
    }

    // MARK: Long-press menus

    private func menu(for novel: LibraryNovel) -> UIMenu {
        var top: [UIMenuElement] = []
        if let resume = app.progress[novel.id]?.resumeChapterId {
            top.append(UIAction(title: "Continue Reading", image: UIImage(systemName: "book")) { [weak self] _ in
                self?.app.read(novel: novel.id, title: novel.title, chapter: resume)
            })
        }
        top.append(UIMenu(title: "Mark All", image: UIImage(systemName: "checkmark.circle"), children: [
            UIAction(title: "Read", image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in self?.markAll([novel.id], read: true) },
            UIAction(title: "Unread", image: UIImage(systemName: "circle")) { [weak self] _ in self?.markAll([novel.id], read: false) },
        ]))
        let count = (novel.categoryIds ?? []).count
        let settings: [UIMenuElement] = [
            UIAction(title: count == 0 ? "Categories" : "Categories · \(count)", image: UIImage(systemName: "folder")) { [weak self] _ in
                self?.navigation?.presentSheet(CategoryPicker(target: .novel(novel)), detents: [.medium(), .large()], small: true)
            },
            UIAction(title: novel.notifyNewChapters ? "Stop Notifying on New Chapters" : "Notify on New Chapters",
                     image: UIImage(systemName: novel.notifyNewChapters ? "bell.slash" : "bell")) { [weak self] _ in
                guard let self else { return }
                let on = !novel.notifyNewChapters
                self.app.attempt { try await self.app.setNotify(novel.id, on) }
            },
            // To this device, and to the server's cache: two different things.
            UIAction(title: "Keep Next \(app.keptCount) on This Device", image: UIImage(systemName: "arrow.down.circle"),
                     state: app.isKept(novel.id) ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.app.setKept([novel.id], !self.app.isKept(novel.id))
            },
            UIAction(title: "Server Auto-Download", image: UIImage(systemName: "square.and.arrow.down.on.square"),
                     state: novel.autoDownloadNewChapters ? .on : .off) { [weak self] _ in
                guard let self else { return }
                let on = !novel.autoDownloadNewChapters
                self.app.attempt { try await self.app.setAutoDownload(novel.id, on) }
            },
        ]
        let actions: [UIMenuElement] = [
            UIAction(title: "Check for New Chapters", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
                guard let self, self.app.sourceChecks[novel.id] != .checking else { return }
                Task {
                    do {
                        let new = try await self.app.checkSource(novel.id)
                        self.app.say(SourceCheck.done(new: new, at: Date()).text + " in \(novel.title)")
                    } catch { self.app.say(error.localizedDescription) }
                }
            },
            UIAction(title: "Migrate Source", image: UIImage(systemName: "arrow.left.arrow.right")) { [weak self] _ in self?.migrate(novel) },
        ]
        var downloads: [UIMenuElement] = [UIMenu(title: "Download", image: UIImage(systemName: "arrow.down.circle"), children: [
            UIAction(title: "Next 10 Chapters", image: UIImage(systemName: "arrow.down.circle")) { [weak self] _ in self?.download(novel, ahead: 10) },
            UIAction(title: "Next 25 Chapters", image: UIImage(systemName: "arrow.down.circle")) { [weak self] _ in self?.download(novel, ahead: 25) },
            UIAction(title: "Unread Chapters", image: UIImage(systemName: "circle")) { [weak self] _ in self?.download(novel, ahead: .max) },
            UIAction(title: "All Chapters", image: UIImage(systemName: "arrow.down.circle.dotted")) { [weak self] _ in self?.download(novel) },
        ])]
        if downloaded.contains(novel.id) {
            downloads.append(UIAction(title: "Delete All Downloads", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.confirmDeleteDownloads(novel)
            })
        }
        let remove = UIAction(title: "Remove from Library", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            self?.confirmRemove(novel)
        }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: top),
            UIMenu(options: .displayInline, children: settings),
            UIMenu(options: .displayInline, children: actions),
            UIMenu(options: .displayInline, children: downloads),
            UIMenu(options: .displayInline, children: [remove]),
        ])
    }

    /// From a long-press menu: centred, as there is no button left to point at.
    private func confirmDeleteDownloads(_ novel: LibraryNovel) {
        let alert = UIAlertController(title: "Delete all downloads?", message: "The downloaded chapters of \(novel.title) will be deleted from this device.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in self?.app.downloads.deleteNovel(novel.id) })
        presenter.present(alert, animated: true)
    }

    /// ⌘F.
    func findInLibrary() {
        navigationItem.searchController?.isActive = true
        DispatchQueue.main.async { [weak self] in self?.navigationItem.searchController?.searchBar.becomeFirstResponder() }
    }

    private func confirmRemove(_ novel: LibraryNovel) {
        let alert = UIAlertController(title: "Remove this novel from your Library?",
                                      message: "\(novel.title) will be removed. Reading history and device downloads are kept.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Remove", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.app.attempt { try await self.app.removeFromLibrary(novel.id) }
        })
        if app.downloadCount(novel: novel.id) > 0 {
            alert.addAction(UIAlertAction(title: "Remove and Delete Downloads", style: .destructive) { [weak self] _ in
                guard let self else { return }
                self.app.attempt { try await self.app.removeFromLibrary(novel.id, deletingDownloads: true) }
            })
        }
        presenter.present(alert, animated: true)
    }

    private func migrate(_ novel: LibraryNovel) {
        guard let navigation else { return }
        weak var sheet: UIViewController?
        sheet = navigation.presentSheet(MigrateSheet(novelId: novel.id, title: novel.title) { [weak self] target in
            // From below: a question may still be going away on top of the sheet.
            sheet?.presentingViewController?.dismiss(animated: true)
            guard let self else { return }
            Task { await self.app.loadLibrary() }
            self.navigation?.push(.novel(id: target, title: ""))
        })
    }

    /// Device downloads need the chapter list, which the Library feed does not carry.
    private func download(_ novel: LibraryNovel, ahead: Int? = nil) {
        Task {
            // As the novel's own page has it: saved for offline, and with the marks still to be sent.
            let plan = await app.planDownload([novel.id], ahead: ahead)
            guard plan.without == 0 else { return app.say(plan.error ?? "No chapters yet.") }
            let queue: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                self.app.say(DownloadRules.said(self.app.start(plan)))
            }
            guard plan.count > DownloadRules.askAbove else { return queue() }
            let alert = UIAlertController(title: "Download \(plan.count) chapters?", message: DownloadRules.takesTime,
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Download", style: .default) { _ in queue() })
            presenter.present(alert, animated: true)
        }
    }

    /// For several at once it can come to hundreds of chapters.
    private func keepNext(_ ids: [String]) {
        let keep: @MainActor () -> Void = { [weak self] in
            self?.app.setKept(ids, true)
            self?.endSelecting()
        }
        let most = app.keptChapters(app.keptCount, for: ids.filter { !app.isKept($0) })
        guard most > DownloadRules.askAbove else { return keep() }
        let alert = UIAlertController(title: "Download up to \(most) chapters?", message: DownloadRules.takesTime, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Download", style: .default) { _ in keep() })
        presenter.present(alert, animated: true)
    }

    /// Several novels at once: their lists are looked at first, then one summary says what it comes to.
    private func download(_ ids: [String], ahead: Int) {
        countLabel.text = "Looking at \(ids.count) \(ids.count == 1 ? "novel" : "novels")…"
        countLabel.sizeToFit()
        actionsItem.isEnabled = false
        Task {
            let plan = await app.planDownload(ids, ahead: ahead)
            // Done was tapped meanwhile: not wanted any more.
            guard isEditing else { return }
            endSelecting()
            confirmDownload(plan)
        }
    }

    private func confirmDownload(_ plan: AppModel.DownloadPlan) {
        let some = plan.novels.filter { !$0.chapters.isEmpty }.count
        var lines: [String] = []
        if plan.without > 0 { lines.append("\(plan.without) \(plan.without == 1 ? "novel has" : "novels have") no chapter list here yet and \(plan.without == 1 ? "is" : "are") left out.") }
        guard plan.count > 0 else {
            return app.say((["Nothing new to download."] + lines).joined(separator: " "))
        }
        lines.append(DownloadRules.takesTime)
        let alert = UIAlertController(title: "Download \(plan.count) \(plan.count == 1 ? "chapter" : "chapters") of \(some) \(some == 1 ? "novel" : "novels")?",
                                      message: lines.joined(separator: "\n\n"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Download", style: .default) { [weak self] _ in
            guard let self else { return }
            self.app.say(DownloadRules.said(self.app.start(plan)))
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        })
        presenter.present(alert, animated: true)
    }

    private func menu(for book: Publication) -> UIMenu {
        let read = UIAction(title: app.readTitle(for: book), image: UIImage(systemName: "book")) { [weak self] _ in
            self?.app.openToRead(book)
        }
        var state: [UIMenuElement] = []
        if book.finished == true {
            state.append(UIAction(title: "Undo Finished", image: UIImage(systemName: "arrow.uturn.backward"), attributes: .destructive) { [weak self] _ in
                self?.confirm(title: "Undo finished?", message: "This removes the finish date. Your place in the book is kept.", action: "Undo Finished") {
                    guard let self else { return }
                    self.change { try await self.app.setFinished(book.id, false) }
                }
            })
        } else {
            state.append(UIAction(title: "Mark as Finished", image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
                guard let self else { return }
                self.change { try await self.app.setFinished(book.id, true) }
            })
        }
        state.append(UIAction(title: "Start From Beginning", image: UIImage(systemName: "arrow.counterclockwise"), attributes: .destructive) { [weak self] _ in
            self?.confirm(title: "Start from the beginning?", message: "This clears your saved place in the book.", action: "Start Over") {
                guard let self else { return }
                self.change { try await self.app.startOver(book.id) }
            }
        })
        var offline: [UIMenuElement] = []
        if let job = app.books.jobs[book.id] {
            offline.append(job.failed != nil
                ? UIAction(title: "Retry Offline Download", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.app.books.download(book) }
                : UIAction(title: "Cancel Offline Download", image: UIImage(systemName: "xmark")) { [weak self] _ in self?.app.books.cancel(book.id) })
        } else {
            let installed = app.books.installed[book.id]
            if installed == nil || installed?.revisionId != book.activeRevisionId {
                offline.append(UIAction(title: installed == nil ? "Download for Offline" : "Update Offline Copy",
                                        image: UIImage(systemName: installed == nil ? "arrow.down.circle" : "arrow.clockwise")) { [weak self] _ in
                    self?.app.books.download(book)
                })
            }
            if installed != nil {
                offline.append(UIAction(title: "Remove Offline Copy", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.app.books.remove(book.id)
                })
            }
        }
        return UIMenu(children: [read, UIMenu(options: .displayInline, children: state), UIMenu(options: .displayInline, children: offline)])
    }

    // MARK: Questions

    /// Where alerts go: above whatever is showing (the search, a sheet).
    private var presenter: UIViewController {
        var top: UIViewController = navigationController ?? self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    /// Changes a book on the server and refreshes the shelf, or says why it couldn't.
    private func change(_ work: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do {
                try await work()
                await app.loadPublications(force: true)
            } catch { app.say(error.localizedDescription) }
        }
    }

    private func confirm(title: String, message: String, action: String, perform: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: action, style: .destructive) { _ in perform() })
        presenter.present(alert, animated: true)
    }
}

// MARK: - Collection view

extension LibraryViewController: UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateMetricsProbe()
        // UIKit moves the grid again on a later layout pass after a header or shelf change
        // (measured: Books -> Novels left the search field folded after the settle had run).
        if holding { settleNow(force: true) }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        readerScrolled = true
        settleUntil = nil
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? CoverCell)?.setEditing(isEditing, animated: false)
        (cell as? CoverListCell)?.setEditing(isEditing, animated: false)
    }

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard isEditing else { return true }
        if (collectionView.indexPathsForSelectedItems?.count ?? 0) >= 500 {
            // Once, not for every cover a drag passes over.
            if !saidLimit { app.say("The server accepts up to 500 novels in one bulk action.") }
            saidLimit = true
            return false
        }
        return true
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let key = dataSource.itemIdentifier(for: indexPath) else { return }
        if isEditing {
            if let cell = collectionView.cellForItem(at: indexPath) {
                if #available(iOS 17.5, *) { selectionFeedback.selectionChanged(at: cell.center) } else { selectionFeedback.selectionChanged() }
            }
            updateSelectionUI()
            return
        }
        collectionView.deselectItem(at: indexPath, animated: true)
        open(key)
    }

    func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        if isEditing { updateSelectionUI() }
    }

    // A two-finger drag starts selecting anywhere; while selecting, a one-finger drag across covers selects them.
    func collectionView(_ collectionView: UICollectionView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        shelf == .novels
    }

    func collectionView(_ collectionView: UICollectionView, didBeginMultipleSelectionInteractionAt indexPath: IndexPath) {
        setEditing(true, animated: true)
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard !isEditing, indexPaths.count == 1, let key = dataSource.itemIdentifier(for: indexPaths[0]), let item = items[key] else { return nil }
        let menu: UIMenu?
        if key.hasPrefix("novel:") {
            menu = app.inLibrary(item.id).map { self.menu(for: $0) }
        } else {
            menu = app.publications.first { $0.id == item.id }.map { self.menu(for: $0) }
        }
        guard let menu else { return nil }
        return UIContextMenuConfiguration(identifier: key as NSString, previewProvider: nil) { _ in menu }
    }

    /// The lifted cover keeps its rounded corners; a list row lifts with some room around it.
    func collectionView(_ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
                        highlightPreviewForItemAt indexPath: IndexPath) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return nil }
        let parameters = UIPreviewParameters()
        if cell is CoverListCell {
            parameters.visiblePath = UIBezierPath(roundedRect: cell.bounds.insetBy(dx: -8, dy: -8), cornerRadius: 12)
        } else {
            parameters.visiblePath = UIBezierPath(roundedRect: cell.bounds, cornerRadius: 5)
        }
        return UITargetedPreview(view: cell.contentView, parameters: parameters)
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
                        dismissalPreviewForItemAt indexPath: IndexPath) -> UITargetedPreview? {
        self.collectionView(collectionView, contextMenuConfiguration: configuration, highlightPreviewForItemAt: indexPath)
    }

    /// Warm the cover cache for rows about to scroll in, as Photos and Books do.
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let api = app.api
        for indexPath in indexPaths {
            guard let key = dataSource.itemIdentifier(for: indexPath), let url = items[key]?.cover,
                  CoverCache.shared.cached(url) == nil else { continue }
            Task { _ = await CoverCache.shared.cover(for: url, api: api) }
        }
    }
}

extension LibraryViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != novelQuery.text || text != bookQuery.text else { return }
        novelQuery.text = text
        bookQuery.text = text
        refresh(animated: true)
    }
}

/// A message in the middle of the screen when a shelf has nothing to show, with what to do about it.
/// It sits over the grid rather than in it, so the shelf picker above stays where it is.
final class EmptyStateView: UIStackView {
    struct Action {
        let title: String
        var id: String? = nil
        var prominent = false
        let perform: () -> Void
    }

    private let imageView = UIImageView()
    private let titleLabel = UILabel()
    private let textLabel = UILabel()
    private let buttons = UIStackView()
    private var shown: String?

    init() {
        super.init(frame: .zero)
        axis = .vertical
        alignment = .center
        spacing = 8
        imageView.preferredSymbolConfiguration = .init(font: .systemFont(ofSize: 44, weight: .regular))
        imageView.tintColor = .secondaryLabel
        titleLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .bold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        titleLabel.textAlignment = .center
        textLabel.font = .preferredFont(forTextStyle: .body)
        textLabel.adjustsFontForContentSizeCategory = true
        textLabel.textColor = .secondaryLabel
        textLabel.numberOfLines = 0
        textLabel.textAlignment = .center
        buttons.axis = .vertical
        buttons.alignment = .center
        buttons.spacing = 8
        addArrangedSubview(imageView)
        setCustomSpacing(14, after: imageView)
        addArrangedSubview(titleLabel)
        addArrangedSubview(textLabel)
        setCustomSpacing(16, after: textLabel)
        addArrangedSubview(buttons)
    }

    required init(coder: NSCoder) { fatalError() }

    func show(image: String, title: String, text: String?, actions: [Action]) {
        let key = ([image, title, text ?? ""] + actions.map(\.title)).joined(separator: "|")
        isHidden = false
        // Rebuilt only when what it says changes; the buttons' actions are kept current regardless.
        guard key != shown else {
            for (button, action) in zip(buttons.arrangedSubviews.compactMap { $0 as? UIButton }, actions) { setAction(action, on: button) }
            return
        }
        shown = key
        imageView.image = UIImage(systemName: image)
        titleLabel.text = title
        textLabel.text = text
        textLabel.isHidden = (text ?? "").isEmpty
        buttons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for action in actions {
            let button = UIButton(configuration: Self.style(prominent: action.prominent))
            button.configuration?.title = action.title
            button.accessibilityIdentifier = action.id
            setAction(action, on: button)
            buttons.addArrangedSubview(button)
        }
        buttons.isHidden = actions.isEmpty
    }

    func hide() {
        isHidden = true
    }

    /// Only the buttons take touches; elsewhere a drag reaches the grid below, to pull to refresh.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        var view = hit
        while let current = view, current !== self {
            if current is UIControl { return hit }
            view = current.superview
        }
        return nil
    }

    private func setAction(_ action: Action, on button: UIButton) {
        let id = UIAction.Identifier("empty.action")
        button.removeAction(identifiedBy: id, for: .touchUpInside)
        button.addAction(UIAction(identifier: id) { _ in action.perform() }, for: .touchUpInside)
    }

    private static func style(prominent: Bool) -> UIButton.Configuration {
        if #available(iOS 26.0, *) { return prominent ? .prominentGlass() : .glass() }
        return prominent ? .borderedProminent() : .borderless()
    }
}
