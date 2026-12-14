import SwiftUI
import UIKit

/// A novel's page as Apple's apps build long lists: one UICollectionView with native list
/// rows for the chapters (reused, diffed, only changed rows reconfigured), a pinned section
/// header, and the SwiftUI cover header and shelves hosted as the first and last cells.
struct ChapterListView<Header: View, ChapterHeader: View, Footer: View>: UIViewRepresentable {
    enum Download: Hashable { case none, queued, done }

    var chapters: [ChapterSummary]
    var showChapters: Bool
    var resumeId: String?
    var selecting: Bool
    var selected: Set<String>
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
    var header: () -> Header
    var chapterHeader: () -> ChapterHeader
    var footer: () -> Footer
    var onTap: (String) -> Void
    var menu: (String) -> UIMenu?
    var onRefresh: () async -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UICollectionView {
        let coordinator = context.coordinator
        let view = UICollectionView(frame: .zero, collectionViewLayout: coordinator.makeLayout())
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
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
    final class Coordinator: NSObject, UICollectionViewDelegate {
        var parent: ChapterListView
        private var dataSource: UICollectionViewDiffableDataSource<String, String>?
        private var states: [String: RowState] = [:]
        private var lastIds: [String] = []
        private var lastShowChapters = false
        private var lastOrderKey: AnyHashable?
        /// The filter or sort changed; its new rows arrive in a later update.
        private var revealPending = false
        private weak var collectionView: UICollectionView?
        private weak var headerCell: UICollectionViewCell?
        private weak var footerCell: UICollectionViewCell?
        private weak var barCell: UICollectionViewCell?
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
                    return NSCollectionLayoutSection.list(using: config, layoutEnvironment: environment)
                }
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(240))
                let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
                return NSCollectionLayoutSection(group: group)
            }
        }

        func attach(_ view: UICollectionView) {
            collectionView = view
            let host = UICollectionView.CellRegistration<UICollectionViewCell, String> { [weak self] cell, _, id in
                guard let self else { return }
                cell.backgroundConfiguration = .clear()
                if id == Self.headerId { self.headerCell = cell; self.hostHeader(cell) }
                else if id == Self.barId { self.barCell = cell; self.hostChapterHeader(cell) }
                else { self.footerCell = cell; self.hostFooter(cell) }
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

        private func host<V: View>(_ cell: UICollectionViewCell, _ kind: String, _ key: AnyHashable, _ make: () -> V) {
            let box: HostedBox
            if let existing = boxes[kind] { box = existing } else { box = HostedBox(); boxes[kind] = box }
            if keys[kind] != key || box.view == nil {
                keys[kind] = key
                let animated = box.view != nil && transaction.animation != nil
                withTransaction(transaction) { box.view = AnyView(make()) }
                if animated, let collectionView {
                    UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
                        collectionView.collectionViewLayout.invalidateLayout()
                        collectionView.layoutIfNeeded()
                    }
                }
            }
            if cellKinds[ObjectIdentifier(cell)] != kind {
                cellKinds[ObjectIdentifier(cell)] = kind
                cell.contentConfiguration = UIHostingConfiguration { HostedBoxView(box: box) }.margins(.all, 0)
            }
        }
        private func hostHeader(_ cell: UICollectionViewCell) { host(cell, "header", parent.headerKey, parent.header) }
        private func hostFooter(_ cell: UICollectionViewCell) { host(cell, "footer", parent.footerKey, parent.footer) }
        private func hostChapterHeader(_ cell: UICollectionViewCell) { host(cell, "bar", parent.barKey, parent.chapterHeader) }

        func apply(transaction: Transaction = Transaction()) {
            guard let dataSource else { return }
            // A change made with animation (More/Less on the description) reaches the hosted
            // parts inside that animation, and the list then resizes the cell in step with
            // it instead of snapping to the new height.
            self.transaction = transaction
            defer { self.transaction = Transaction() }
            let started = CFAbsoluteTimeGetCurrent()
            defer { PerfProbe.shared.record("list.apply", CFAbsoluteTimeGetCurrent() - started) }
            // The hosted parts are rebuilt only if what they show changed.
            if let headerCell { hostHeader(headerCell) }
            if let footerCell { hostFooter(footerCell) }
            if let barCell { hostChapterHeader(barCell) }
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
            content.secondaryTextProperties.color = .tertiaryLabel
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
            case .queued:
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
                                       state.download == .done ? "downloaded" : nil, state.resume ? "reading here" : nil,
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

        func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
            guard let id = dataSource?.itemIdentifier(for: indexPath) else { return false }
            return states[id] != nil
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: true)
            if let id = dataSource?.itemIdentifier(for: indexPath), states[id] != nil { parent.onTap(id) }
        }

        func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
            guard indexPaths.count == 1, let id = dataSource?.itemIdentifier(for: indexPaths[0]),
                  let state = states[id], !state.selecting, let menu = parent.menu(id) else { return nil }
            return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { _ in menu }
        }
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
    var body: some View { box.view }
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
