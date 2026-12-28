import SwiftUI
import UIKit

struct ChapterJump: Equatable { var id: String; var token = UUID() }

/// A novel's page as Apple's apps build long lists: one UICollectionView with native list
/// rows for the chapters (reused, diffed, only changed rows reconfigured), a pinned section
/// header, and the SwiftUI cover header and shelves hosted as the first and last cells.
struct ChapterListView<Header: View, ChapterHeader: View, Footer: View>: UIViewRepresentable {
    enum Download: Hashable { case none, queued, active, done, failed }

    var chapters: [ChapterSummary]
    var showChapters: Bool
    var resumeId: String?
    var selecting: Bool
    var selected: Set<String>
    /// The bar above the chapters is a search field: it stays at the top while it is.
    var searching: Bool
    var numberTitles: Bool
    var download: (String) -> Download
    /// The values each hosted part shows: it is rebuilt only when its key changes.
    /// (App-wide settings and observed model reads inside it update it on their own.)
    var headerKey: AnyHashable
    var barKey: AnyHashable
    var footerKey: AnyHashable
    /// The filter and sort in effect: when it changes, the top of the chapter list is
    /// brought into view (as in Mail), instead of staying anchored to whatever was visible.
    var orderKey: AnyHashable
    /// A chapter to bring into view, once for each token.
    var jump: ChapterJump? = nil
    var header: () -> Header
    var chapterHeader: () -> ChapterHeader
    var footer: () -> Footer
    var onTap: (String) -> Void
    /// What is selected after a finger was drawn down the checkmarks.
    var onSelect: (Set<String>) -> Void = { _ in }
    var menu: (String) -> UIMenu?
    var onRefresh: () async -> Void
    /// Swipe actions for a chapter row, as Mail's: leading marks, trailing files away.
    var leadingSwipe: ((String) -> UISwipeActionsConfiguration?)? = nil
    var trailingSwipe: ((String) -> UISwipeActionsConfiguration?)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UICollectionView {
        let coordinator = context.coordinator
        let view = ChapterCollectionView(frame: .zero, collectionViewLayout: coordinator.makeLayout())
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .onDrag
        view.delegate = coordinator
        let refresh = UIRefreshControl()
        refresh.addTarget(coordinator, action: #selector(Coordinator.refresh(_:)), for: .valueChanged)
        view.refreshControl = refresh
        coordinator.attach(view)
        coordinator.apply()
        return view
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.apply(transaction: context.transaction)
    }

    /// What a row shows, apart from its chapter: a change here reconfigures just that row.
    struct RowState: Hashable {
        var chapter: ChapterSummary
        var resume: Bool
        var download: Download
        var selecting: Bool
        var selected: Bool
        var numberTitle: Bool
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate, UIGestureRecognizerDelegate {
        var parent: ChapterListView
        private var dataSource: UICollectionViewDiffableDataSource<String, String>?
        private var states: [String: RowState] = [:]
        private var lastIds: [String] = []
        private var lastShowChapters = false
        private var lastOrderKey: AnyHashable?
        private var lastJump: UUID?
        /// The filter or sort changed; its new rows arrive in a later update.
        private var revealPending = false
        private weak var collectionView: UICollectionView?
        /// Each hosted part is hosted once and fed new content through an observed box, so a
        /// change is a SwiftUI update in place. Replacing a cell's hosting configuration cost
        /// ~70 ms each time, even for one line of text.
        private var boxes: [String: HostedBox] = [:]
        private var keys: [String: AnyHashable] = [:]
        private var transaction = Transaction()
        private var cellKinds: [ObjectIdentifier: String] = [:]

        static var headerId: String { "page.header" }
        static var footerId: String { "page.footer" }
        static var barId: String { "page.chapterBar" }

        init(_ parent: ChapterListView) { self.parent = parent }

        func makeLayout() -> UICollectionViewLayout {
            UICollectionViewCompositionalLayout { [weak self] index, environment in
                let kind = self?.dataSource?.sectionIdentifier(for: index) ?? "header"
                if kind == "chapters" {
                    var config = UICollectionLayoutListConfiguration(appearance: .plain)
                    config.backgroundColor = .clear
                    // No swipes while selecting: a sideways drag there should only select.
                    config.leadingSwipeActionsConfigurationProvider = { [weak self] path in
                        guard let self, let id = self.dataSource?.itemIdentifier(for: path),
                              let state = self.states[id], !state.selecting else { return nil }
                        return self.parent.leadingSwipe?(id)
                    }
                    config.trailingSwipeActionsConfigurationProvider = { [weak self] path in
                        guard let self, let id = self.dataSource?.itemIdentifier(for: path),
                              let state = self.states[id], !state.selecting else { return nil }
                        return self.parent.trailingSwipe?(id)
                    }
                    return NSCollectionLayoutSection.list(using: config, layoutEnvironment: environment)
                }
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(240))
                let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
                return NSCollectionLayoutSection(group: group)
            }
        }

        // MARK: Selecting by dragging

        /// Down the column of checkmarks, as in Mail: every row passed takes the first one's new state.
        private let drag = UIPanGestureRecognizer()
        private var dragged: (first: Int, adding: Bool, before: Set<String>, last: Int)?
        private var scroller: CADisplayLink?
        private let checkColumn: CGFloat = 72

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === drag, let view = collectionView, parent.selecting else { return false }
            let p = drag.location(in: view), v = drag.velocity(in: view)
            return p.x < checkColumn && abs(v.y) > abs(v.x) && row(at: p) != nil
        }

        private func row(at point: CGPoint) -> Int? {
            guard let view = collectionView, let path = view.indexPathForItem(at: CGPoint(x: view.bounds.midX, y: point.y)),
                  let id = dataSource?.itemIdentifier(for: path), states[id] != nil else { return nil }
            return lastIds.firstIndex(of: id)
        }

        @objc private func dragSelect(_ g: UIPanGestureRecognizer) {
            guard let view = collectionView else { return }
            switch g.state {
            case .began:
                // Where the finger came down, a little before it counted as a drag.
                let p = g.location(in: view), moved = g.translation(in: view)
                guard let first = row(at: CGPoint(x: p.x, y: p.y - moved.y)) ?? row(at: p) else { return }
                dragged = (first, !parent.selected.contains(lastIds[first]), parent.selected, -1)
                extend()
                let link = CADisplayLink(target: self, selector: #selector(scrollAtTheEdge))
                link.add(to: .main, forMode: .common)
                scroller = link
            case .changed:
                extend()
            default:
                dragged = nil
                scroller?.invalidate()
                scroller = nil
            }
        }

        private func extend() {
            guard let view = collectionView, let dragged, let now = row(at: drag.location(in: view)), now != dragged.last else { return }
            self.dragged?.last = now
            // The list may have changed under the finger: only the rows there are.
            guard let range = SelectionRange.clamped(dragged.first, now, count: lastIds.count) else { return }
            let passed = Set(lastIds[range])
            parent.onSelect(dragged.adding ? dragged.before.union(passed) : dragged.before.subtracting(passed))
            UISelectionFeedbackGenerator().selectionChanged()
        }

        /// Held near the top or bottom, the list goes on under the finger.
        @objc private func scrollAtTheEdge() {
            guard let view = collectionView, dragged != nil else { return }
            let y = drag.location(in: view).y - view.contentOffset.y, edge: CGFloat = 90
            let top = view.adjustedContentInset.top + edge, bottom = view.bounds.height - view.adjustedContentInset.bottom - edge
            let step: CGFloat = y < top ? (y - top) / 8 : y > bottom ? (y - bottom) / 8 : 0
            guard step != 0 else { return }
            let most = max(-view.adjustedContentInset.top, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
            view.contentOffset.y = min(max(view.contentOffset.y + step, -view.adjustedContentInset.top), most)
            extend()
        }

        func attach(_ view: UICollectionView) {
            collectionView = view
            drag.addTarget(self, action: #selector(dragSelect(_:)))
            drag.delegate = self
            view.addGestureRecognizer(drag)
            view.panGestureRecognizer.require(toFail: drag)
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardShown), name: UIResponder.keyboardDidShowNotification, object: nil)
            let host = UICollectionView.CellRegistration<UICollectionViewCell, String> { [weak self] cell, _, id in
                guard let self else { return }
                cell.backgroundConfiguration = .clear()
                // A growing header reveals its new lines as it opens instead of drawing them
                // over the rows still sliding down.
                cell.clipsToBounds = true
                if id == Self.headerId { self.host(cell, "header") }
                else if id == Self.barId { self.host(cell, "bar") }
                else { self.host(cell, "footer") }
            }
            let row = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
                guard let self, let state = self.states[id] else { return }
                Self.configure(cell, state)
            }
            let source = UICollectionViewDiffableDataSource<String, String>(collectionView: view) { collectionView, indexPath, id in
                if id == Self.headerId || id == Self.footerId || id == Self.barId {
                    return collectionView.dequeueConfiguredReusableCell(using: host, for: indexPath, item: id)
                }
                return collectionView.dequeueConfiguredReusableCell(using: row, for: indexPath, item: id)
            }
            dataSource = source
        }

        /// Brings a hosted part's content up to date. The cells only show the box, so this
        /// needs no cell: cells are reused between the parts, and a remembered cell can
        /// be showing another part by now (the page header once showed the chapter bar).
        private func refresh(_ kind: String) {
            let p = parent
            let key: AnyHashable
            let make: () -> AnyView
            switch kind {
            case "header": key = p.headerKey; make = { AnyView(p.header()) }
            case "bar": key = p.barKey; make = { AnyView(p.chapterHeader()) }
            default: key = p.footerKey; make = { AnyView(p.footer()) }
            }
            let box: HostedBox
            if let existing = boxes[kind] { box = existing } else { box = HostedBox(); boxes[kind] = box }
            guard keys[kind] != key || box.view == nil else { return }
            keys[kind] = key
            let updating = box.view != nil
            let kept = updating && kind == "header" ? collectionView?.contentOffset : nil
            withTransaction(transaction) { box.view = make() }
            if let kept, let collectionView,
               collectionView.visibleCells.contains(where: { cellKinds[ObjectIdentifier($0)] == kind }) {
                // The header's height can change in place (More on the description). Size it now
                // and keep the scroll position, so it opens downward. Left to the list's own
                // self-sizing a pass later, the list kept the Chapters row still and pushed the
                // cover and buttons up off the screen over a few frames.
                for cell in collectionView.visibleCells where cellKinds[ObjectIdentifier(cell)] == kind {
                    cell.contentView.setNeedsLayout()
                    cell.contentView.layoutIfNeeded()
                }
                UIView.performWithoutAnimation {
                    collectionView.collectionViewLayout.invalidateLayout()
                    collectionView.layoutIfNeeded()
                    let inset = collectionView.adjustedContentInset
                    let lowest = max(-inset.top, collectionView.contentSize.height - collectionView.bounds.height + inset.bottom)
                    collectionView.contentOffset.y = min(max(kept.y, -inset.top), lowest)
                }
            }
        }

        private func host(_ cell: UICollectionViewCell, _ kind: String) {
            refresh(kind)
            guard let box = boxes[kind] else { return }
            if cellKinds[ObjectIdentifier(cell)] != kind {
                cellKinds[ObjectIdentifier(cell)] = kind
                cell.contentConfiguration = UIHostingConfiguration { HostedBoxView(box: box, pinTop: kind == "header") }.margins(.all, 0)
            }
        }

        func apply(transaction: Transaction = Transaction()) {
            guard let dataSource else { return }
            // A change made with animation (More/Less on the description) reaches the hosted
            // parts inside that animation, and the list then resizes the cell in step with
            // it instead of snapping to the new height.
            self.transaction = transaction
            defer { self.transaction = Transaction() }
            let started = CFAbsoluteTimeGetCurrent()
            defer { PerfProbe.shared.record("list.apply", CFAbsoluteTimeGetCurrent() - started) }
            defer { jumpIfAsked() }
            // The hosted parts are rebuilt only if what they show changed.
            // Only parts already on screen once; the rest are built when first shown.
            for kind in ["header", "footer", "bar"] where boxes[kind] != nil { refresh(kind) }
            PerfProbe.shared.record("list.host", CFAbsoluteTimeGetCurrent() - started)

            let p = parent
            let list = p.showChapters ? p.chapters : []
            var next: [String: RowState] = [:]
            next.reserveCapacity(list.count)
            var changed: [String] = []
            for chapter in list {
                let state = RowState(chapter: chapter, resume: chapter.id == p.resumeId, download: p.download(chapter.id),
                                     selecting: p.selecting, selected: p.selected.contains(chapter.id), numberTitle: p.numberTitles)
                if let old = states[chapter.id], old != state { changed.append(chapter.id) }
                next[chapter.id] = state
            }
            states = next
            let ids = list.map(\.id)
            defer { holdSearch(newRows: ids != rowsHeld); rowsHeld = ids }
            let orderChanged = lastOrderKey != nil && p.orderKey != lastOrderKey
            if orderChanged { revealPending = true }
            lastOrderKey = p.orderKey
            if p.showChapters != lastShowChapters || dataSource.snapshot().numberOfSections == 0 {
                // The page's layout itself changed (first load, or chapters appearing).
                lastIds = ids
                lastShowChapters = p.showChapters
                var snapshot = NSDiffableDataSourceSnapshot<String, String>()
                snapshot.appendSections(["header"])
                snapshot.appendItems([Self.headerId], toSection: "header")
                if p.showChapters {
                    snapshot.appendSections(["bar"])
                    snapshot.appendItems([Self.barId], toSection: "bar")
                    snapshot.appendSections(["chapters"])
                    snapshot.appendItems(ids, toSection: "chapters")
                }
                snapshot.appendSections(["footer"])
                snapshot.appendItems([Self.footerId], toSection: "footer")
                dataSource.applySnapshotUsingReloadData(snapshot)
            } else {
                if ids != lastIds {
                    // A filter, sort or refresh: only the chapters section changes, so the
                    // header, bar and footer cells are left alone (re-hosting them was the cost).
                    lastIds = ids
                    var section = NSDiffableDataSourceSectionSnapshot<String>()
                    section.append(ids)
                    dataSource.apply(section, to: "chapters", animatingDifferences: false)
                    if revealPending { revealPending = false; revealChapterTop() }
                } else if revealPending && !orderChanged {
                    revealPending = false // the new filter shows the same rows: nothing moves
                }
                let visible = changed.filter { next[$0] != nil }
                if !visible.isEmpty {
                    var snapshot = dataSource.snapshot()
                    snapshot.reconfigureItems(visible)
                    dataSource.apply(snapshot, animatingDifferences: false)
                }
            }
        }

        private func jumpIfAsked() {
            guard let jump = parent.jump, jump.token != lastJump, dataSource?.indexPath(for: jump.id) != nil else { return }
            lastJump = jump.token
            revealPending = false
            centre(jump.id)
            // Rows above it were only estimated until it was scrolled to; now it lands exactly.
            DispatchQueue.main.async { [weak self] in self?.centre(jump.id) }
        }

        private func centre(_ id: String) {
            guard let view = collectionView, let path = dataSource?.indexPath(for: id),
                  path.section < view.numberOfSections, path.item < view.numberOfItems(inSection: path.section) else { return }
            view.layoutIfNeeded()
            view.scrollToItem(at: path, at: .centeredVertically, animated: false)
        }

        // MARK: Searching

        private var holdsSearch = false
        private var rowsHeld: [String] = []

        /// The field goes to the top as the search starts, and back there with each new set of
        /// results. Left where the row was, on an iPhone the keyboard covered every one of them.
        private func holdSearch(newRows: Bool) {
            if parent.searching {
                guard !holdsSearch || newRows else { return }
                let starts = !holdsSearch
                holdsSearch = true
                raiseSearch(animated: starts)
            } else if holdsSearch, !revealPending {
                // Only once the whole list is back: before that the page would drop to its top.
                holdsSearch = false
                collectionView?.contentInset.bottom = 0
            }
        }

        private func raiseSearch(animated: Bool) {
            guard let view = collectionView, view.window != nil, let bar = dataSource?.indexPath(for: Self.barId) else { return }
            view.layoutIfNeeded()
            guard let frame = view.layoutAttributesForItem(at: bar)?.frame else { return }
            let top = frame.minY - view.adjustedContentInset.top
            // Few results, or none, don't fill the page: room below lets the field stay up.
            view.contentInset.bottom = max(0, top + view.bounds.height - view.contentSize.height)
            view.setContentOffset(CGPoint(x: view.contentOffset.x, y: top), animated: animated)
        }

        /// The page may have been laid out anew for the keyboard, or scrolled by the field itself.
        @objc private func keyboardShown() {
            if parent.searching { raiseSearch(animated: false) }
        }

        /// If the list was scrolled past the "Chapters" row, put that row back at the top.
        private func revealChapterTop() {
            guard let view = collectionView, let dataSource,
                  let bar = dataSource.indexPath(for: Self.barId) else { return }
            view.layoutIfNeeded()
            guard let frame = view.layoutAttributesForItem(at: bar)?.frame else { return }
            let top = frame.minY - view.adjustedContentInset.top
            if view.contentOffset.y > top {
                view.setContentOffset(CGPoint(x: view.contentOffset.x, y: top), animated: false)
            }
        }

        private static func spoken(_ download: Download) -> String? {
            switch download {
            case .none: return nil
            case .queued: return "waiting to download"
            case .active: return "downloading"
            case .done: return "downloaded"
            case .failed: return "download failed"
            }
        }

        static func configure(_ cell: UICollectionViewListCell, _ state: RowState) {
            let chapter = state.chapter
            var content = UIListContentConfiguration.subtitleCell()
            content.text = state.numberTitle ? "Chapter \(chapter.number.chapterLabel)" : chapter.title
            content.textProperties.color = chapter.isRead ? .secondaryLabel : .label
            content.textProperties.numberOfLines = 2
            // The number is always findable: in the subtitle, unless the title already leads with it.
            let number = state.numberTitle || chapter.titleShowsNumber ? nil : "Chapter \(chapter.number.chapterLabel)"
            content.secondaryText = [number, WireDate.relative(chapter.publishedAt)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            content.secondaryTextProperties.font = .preferredFont(forTextStyle: .caption1)
            // The faintest grey, on black, is for what has been read: elsewhere the date is to be seen.
            content.secondaryTextProperties.color = chapter.isRead ? .tertiaryLabel : .secondaryLabel
            content.textToSecondaryTextVerticalPadding = 3
            cell.contentConfiguration = content

            var accessories: [UICellAccessory] = []
            // What the chapter has sits at the trailing edge, like Mail's attachment mark.
            func mark(_ symbol: String, _ label: String) {
                let icon = UIImageView(image: UIImage(systemName: symbol))
                icon.tintColor = .tertiaryLabel
                icon.preferredSymbolConfiguration = .init(textStyle: .footnote)
                icon.accessibilityLabel = label
                accessories.append(.customView(configuration: .init(customView: icon, placement: .trailing(), reservedLayoutWidth: .actual)))
            }
            if chapter.hasImages == true { mark("photo", "Has images") }
            if chapter.cached == true { mark("externaldrive", "Cached on server") }
            if state.selecting {
                let check = UIImageView(image: UIImage(systemName: state.selected ? "checkmark.circle.fill" : "circle"))
                check.tintColor = state.selected ? .tintColor : .tertiaryLabel
                check.preferredSymbolConfiguration = .init(textStyle: .title3)
                accessories.append(.customView(configuration: .init(customView: check, placement: .leading(), reservedLayoutWidth: .actual)))
            }
            if state.resume {
                let mark = UIImageView(image: UIImage(systemName: "bookmark.fill"))
                mark.tintColor = .tintColor
                mark.preferredSymbolConfiguration = .init(textStyle: .caption1)
                accessories.append(.customView(configuration: .init(customView: mark, placement: .trailing(), reservedLayoutWidth: .actual)))
            }
            switch state.download {
            case .done:
                let icon = UIImageView(image: UIImage(systemName: "arrow.down.circle.fill"))
                icon.tintColor = .secondaryLabel
                icon.preferredSymbolConfiguration = .init(textStyle: .footnote)
                icon.accessibilityLabel = "Downloaded"
                accessories.append(.customView(configuration: .init(customView: icon, placement: .trailing(), reservedLayoutWidth: .actual)))
            case .queued, .failed:
                // A clock while it waits its turn: a spinner on every row said nothing.
                let failed = state.download == .failed
                let icon = UIImageView(image: UIImage(systemName: failed ? "exclamationmark.triangle" : "clock"))
                icon.tintColor = failed ? .systemOrange : .tertiaryLabel
                icon.preferredSymbolConfiguration = .init(textStyle: .footnote)
                icon.accessibilityLabel = failed ? "Download failed" : "Waiting to download"
                accessories.append(.customView(configuration: .init(customView: icon, placement: .trailing(), reservedLayoutWidth: .actual)))
            case .active:
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                accessories.append(.customView(configuration: .init(customView: spinner, placement: .trailing(), reservedLayoutWidth: .actual)))
            case .none:
                break
            }
            cell.accessories = accessories
            var background = UIBackgroundConfiguration.listPlainCell()
            background.backgroundColor = .clear
            cell.backgroundConfiguration = background

            cell.accessibilityIdentifier = "chapter.\(chapter.id)"
            cell.accessibilityLabel = [content.text, WireDate.relative(chapter.publishedAt), chapter.isRead ? "read" : nil,
                                       Self.spoken(state.download), state.resume ? "reading here" : nil,
                                       state.selecting ? (state.selected ? "selected" : "not selected") : nil]
                .compactMap { $0 }.joined(separator: ", ")
            cell.accessibilityTraits = state.selected ? [.button, .selected] : .button
        }

        @objc func refresh(_ control: UIRefreshControl) {
            Task {
                await parent.onRefresh()
                control.endRefreshing()
            }
        }

        func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
            if indexPath.section == 0 { PerfProbe.shared.count("list.header") }
        }

        func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
            guard let id = dataSource?.itemIdentifier(for: indexPath) else { return false }
            return states[id] != nil
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: true)
            guard let id = dataSource?.itemIdentifier(for: indexPath), states[id] != nil else { return }
            // The reader zooms out of this row, as Aidoku's does, and back into whichever cell
            // shows this chapter when it closes (cells are reused).
            ReaderZoomSources.shared.setFinder(for: ReaderZoomSources.chapter(id)) { [weak collectionView, weak dataSource = self.dataSource] in
                guard let collectionView, let path = dataSource?.indexPath(for: id) else { return nil }
                return collectionView.cellForItem(at: path)
            }
            parent.onTap(id)
        }

        func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
            guard indexPaths.count == 1, let id = dataSource?.itemIdentifier(for: indexPaths[0]),
                  let state = states[id], !state.selecting, let menu = parent.menu(id) else { return nil }
            return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { _ in menu }
        }
    }
}

/// Names no row for the keyboard's focus to start on; the system then takes one on screen.
///
/// Left to itself a collection view names its first cell, and makes it anew when it is scrolled away:
/// here the page header. A menu opening makes the system look for focus. The header came back to life,
/// was measured, moved the list and went again; that made SwiftUI replace the open menu, whose new
/// rows made the system look for focus: about 50 times a second for as long as the menu was open.
final class ChapterCollectionView: UICollectionView {
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        PerfProbe.shared.count("list.focus")
        return []
    }

    override var bounds: CGRect {
        didSet { if bounds != oldValue { PerfProbe.shared.count("list.moved") } }
    }
}

/// Hosted SwiftUI inside UIKit cells does not inherit the app's environment; this restores
/// the model, the accent colour and the text colours the rest of the app uses.
/// Content a hosted cell shows; replacing it updates the cell's SwiftUI in place.
@Observable @MainActor
final class HostedBox {
    var view: AnyView?
}

struct HostedBoxView: View {
    let box: HostedBox
    /// The page header keeps its own height, from the top of its cell, while the cell grows or
    /// shrinks around it (More on the description). Left to fit the cell, it was squeezed into
    /// the old height for the first frames, its parts sliding over each other before snapping open.
    var pinTop = false
    var body: some View {
        if pinTop {
            box.view
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxHeight: .infinity, alignment: .top)
        } else {
            box.view
        }
    }
}

struct HostedAppStyle: ViewModifier {
    let app: AppModel
    @AppStorage("app.accent") private var accentHex = ""
    @AppStorage("app.color.text") private var textHex = ""
    @AppStorage("app.color.textSecondary") private var subHex = ""
    func body(content: Content) -> some View {
        content
            .environment(app)
            .tint(accentHex.isEmpty ? nil : Color(hex: accentHex))
            .modifier(AppTextColors(main: textHex, sub: subHex))
    }
}

/// Main and sub text colours from Display & Theme; untouched when neither is set.
struct AppTextColors: ViewModifier {
    let main: String
    let sub: String
    func body(content: Content) -> some View {
        if main.isEmpty && sub.isEmpty {
            content
        } else {
            content.foregroundStyle(main.isEmpty ? Color.primary : Color(hex: main),
                                    sub.isEmpty ? Color.secondary : Color(hex: sub))
        }
    }
}
