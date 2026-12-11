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
        context.coordinator.apply()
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
        private weak var headerCell: UICollectionViewCell?
        private weak var footerCell: UICollectionViewCell?
        private weak var pinnedHeader: UICollectionViewListCell?

        static var headerId: String { "page.header" }
        static var footerId: String { "page.footer" }

        init(_ parent: ChapterListView) { self.parent = parent }

        func makeLayout() -> UICollectionViewLayout {
            UICollectionViewCompositionalLayout { [weak self] index, environment in
                let kind = self?.dataSource?.sectionIdentifier(for: index) ?? "header"
                if kind == "chapters" {
                    var config = UICollectionLayoutListConfiguration(appearance: .plain)
                    config.backgroundColor = .clear
                    config.headerMode = .supplementary
                    config.headerTopPadding = 0
                    let section = NSCollectionLayoutSection.list(using: config, layoutEnvironment: environment)
                    for item in section.boundarySupplementaryItems { item.pinToVisibleBounds = true }
                    return section
                }
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(240))
                let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
                return NSCollectionLayoutSection(group: group)
            }
        }

        func attach(_ view: UICollectionView) {
            let host = UICollectionView.CellRegistration<UICollectionViewCell, String> { [weak self] cell, _, id in
                guard let self else { return }
                cell.backgroundConfiguration = .clear()
                if id == Self.headerId { self.headerCell = cell; self.hostHeader(cell) }
                else { self.footerCell = cell; self.hostFooter(cell) }
            }
            let row = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
                guard let self, let state = self.states[id] else { return }
                Self.configure(cell, state)
            }
            let pinned = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(elementKind: UICollectionView.elementKindSectionHeader) { [weak self] cell, _, _ in
                guard let self else { return }
                self.pinnedHeader = cell
                self.hostChapterHeader(cell)
            }
            let source = UICollectionViewDiffableDataSource<String, String>(collectionView: view) { collectionView, indexPath, id in
                if id == Self.headerId || id == Self.footerId {
                    return collectionView.dequeueConfiguredReusableCell(using: host, for: indexPath, item: id)
                }
                return collectionView.dequeueConfiguredReusableCell(using: row, for: indexPath, item: id)
            }
            source.supplementaryViewProvider = { collectionView, _, indexPath in
                collectionView.dequeueConfiguredReusableSupplementary(using: pinned, for: indexPath)
            }
            dataSource = source
        }

        private func hostHeader(_ cell: UICollectionViewCell) {
            let view = parent.header()
            cell.contentConfiguration = UIHostingConfiguration { view }.margins(.all, 0)
        }
        private func hostFooter(_ cell: UICollectionViewCell) {
            let view = parent.footer()
            cell.contentConfiguration = UIHostingConfiguration { view }.margins(.all, 0)
        }
        private func hostChapterHeader(_ cell: UICollectionViewListCell) {
            let view = parent.chapterHeader()
            cell.contentConfiguration = UIHostingConfiguration { view }.margins(.all, 0)
            var background = UIBackgroundConfiguration.clear()
            background.backgroundColor = .systemBackground
            cell.backgroundConfiguration = background
        }

        func apply() {
            guard let dataSource else { return }
            // The hosted parts are cheap to refresh and may depend on anything, so they always are.
            if let headerCell { hostHeader(headerCell) }
            if let footerCell { hostFooter(footerCell) }
            if let pinnedHeader { hostChapterHeader(pinnedHeader) }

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
            if ids != lastIds || p.showChapters != lastShowChapters || dataSource.snapshot().numberOfSections == 0 {
                lastIds = ids
                lastShowChapters = p.showChapters
                var snapshot = NSDiffableDataSourceSnapshot<String, String>()
                snapshot.appendSections(["header"])
                snapshot.appendItems([Self.headerId], toSection: "header")
                if p.showChapters {
                    snapshot.appendSections(["chapters"])
                    snapshot.appendItems(ids, toSection: "chapters")
                }
                snapshot.appendSections(["footer"])
                snapshot.appendItems([Self.footerId], toSection: "footer")
                if !changed.isEmpty { snapshot.reconfigureItems(changed.filter { next[$0] != nil }) }
                dataSource.apply(snapshot, animatingDifferences: false)
            } else if !changed.isEmpty {
                var snapshot = dataSource.snapshot()
                snapshot.reconfigureItems(changed)
                dataSource.apply(snapshot, animatingDifferences: false)
            }
        }

        static func configure(_ cell: UICollectionViewListCell, _ state: RowState) {
            let chapter = state.chapter
            var content = UIListContentConfiguration.subtitleCell()
            content.text = state.numberTitle ? "Chapter \(chapter.number.chapterLabel)" : chapter.title
            content.textProperties.color = chapter.isRead ? .secondaryLabel : .label
            content.textProperties.numberOfLines = 2
            let detail = NSMutableAttributedString(string: WireDate.relative(chapter.publishedAt) ?? "")
            for symbol in [chapter.hasImages == true ? "photo" : nil, chapter.cached == true ? "externaldrive" : nil].compactMap({ $0 }) {
                detail.append(NSAttributedString(string: detail.length == 0 ? "" : "  "))
                if let image = UIImage(systemName: symbol)?.withTintColor(.tertiaryLabel, renderingMode: .alwaysOriginal) {
                    detail.append(NSAttributedString(attachment: NSTextAttachment(image: image)))
                }
            }
            content.secondaryAttributedText = detail
            content.secondaryTextProperties.font = .preferredFont(forTextStyle: .caption1)
            content.secondaryTextProperties.color = .tertiaryLabel
            content.textToSecondaryTextVerticalPadding = 3
            cell.contentConfiguration = content

            var accessories: [UICellAccessory] = []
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
