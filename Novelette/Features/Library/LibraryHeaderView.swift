import UIKit

/// The Library grid's first row, which scrolls with the covers: the Novels and Books picker, then on
/// the Novels shelf the category menu (as Aidoku's header row: the category on show with a small
/// chevron, opening a menu), and any note about what the shelf leaves out.
final class LibraryHeaderView: UICollectionReusableView {
    static let kind = "library.header"

    /// What the row shows. The library measures the row for each new content and sizes it to fit.
    struct Content: Equatable {
        var shelf: LibraryShelf
        /// The category on show, or nil for no category row.
        var category: String?
        var offline: Bool
        var note: String?
        /// Room for the AI shelves under the row (0 for none); the shelves are SwiftUI, sized ahead.
        var shelves: CGFloat = 0
    }

    let shelfControl = UISegmentedControl(items: LibraryShelf.allCases.map(\.rawValue))
    let categoryButton = UIButton(configuration: .plain())
    private let categoryRow = UIView()
    private let offlineLabel = UILabel()
    private let noteLabel = UILabel()
    /// Full width, unlike the row above: shelves scroll from edge to edge.
    private let shelvesSlot = UIView()
    private var shelvesHeight: NSLayoutConstraint?
    private var content: Content?
    var onShelf: ((LibraryShelf) -> Void)?
    /// The category menu's items, built each time it opens, so its checkmarks are current and the
    /// menu is never replaced while it is open.
    var categoryItems: (() -> [UIMenuElement])?

    override init(frame: CGRect) {
        super.init(frame: frame)
        shelfControl.accessibilityIdentifier = "library.shelf"
        shelfControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onShelf?(LibraryShelf.allCases[max(0, self.shelfControl.selectedSegmentIndex)])
        }, for: .valueChanged)

        categoryButton.configuration?.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13))
        categoryButton.configuration?.imagePlacement = .trailing
        categoryButton.configuration?.imagePadding = 3
        categoryButton.configuration?.contentInsets = .zero
        categoryButton.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.preferredFont(forTextStyle: .headline)
            return attributes
        }
        categoryButton.tintColor = .label
        categoryButton.showsMenuAsPrimaryAction = true
        categoryButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            done(self?.categoryItems?() ?? [])
        }])
        categoryButton.accessibilityIdentifier = "library.category"
        categoryButton.translatesAutoresizingMaskIntoConstraints = false
        categoryRow.addSubview(categoryButton)

        offlineLabel.font = .preferredFont(forTextStyle: .caption1)
        offlineLabel.adjustsFontForContentSizeCategory = true
        offlineLabel.textColor = .secondaryLabel
        offlineLabel.textAlignment = .center
        let offline = NSMutableAttributedString(string: "")
        offline.append(NSAttributedString(attachment: NSTextAttachment(image: UIImage(systemName: "icloud.slash")!
            .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal))))
        offline.append(NSAttributedString(string: " Offline — showing your saved library"))
        offlineLabel.attributedText = offline

        noteLabel.font = .preferredFont(forTextStyle: .footnote)
        noteLabel.adjustsFontForContentSizeCategory = true
        noteLabel.textColor = .secondaryLabel
        noteLabel.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [shelfControl, categoryRow, offlineLabel, noteLabel])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let guide = safeAreaLayoutGuide
        // Below required, so the stack's own zero height for a hidden row wins.
        let rowHeight = categoryRow.heightAnchor.constraint(equalToConstant: 36)
        rowHeight.priority = .defaultHigh
        shelvesSlot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shelvesSlot)
        let slotHeight = shelvesSlot.heightAnchor.constraint(equalToConstant: 0)
        shelvesHeight = slotHeight
        NSLayoutConstraint.activate([
            rowHeight,
            slotHeight,
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            shelvesSlot.topAnchor.constraint(equalTo: stack.bottomAnchor),
            shelvesSlot.leadingAnchor.constraint(equalTo: leadingAnchor),
            shelvesSlot.trailingAnchor.constraint(equalTo: trailingAnchor),
            shelvesSlot.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: ShelfMetrics.margin),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -ShelfMetrics.margin),
            categoryButton.leadingAnchor.constraint(equalTo: categoryRow.leadingAnchor),
            categoryButton.trailingAnchor.constraint(lessThanOrEqualTo: categoryRow.trailingAnchor),
            categoryButton.centerYAnchor.constraint(equalTo: categoryRow.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    // The picker's selection placed, not slid. The iOS 26 control animates its selection pill to a
    // selection set in code even inside performWithoutAnimation, and again as it is first laid out
    // in the window: a launch on Books showed the pill gliding over from Novels, its edge cut off
    // by the track (recorded frame by frame, Build 74). For a moment after a selection set in code
    // or a first appearance, any animation in the control is dropped each frame, so it shows at
    // its end at once. A tap is left alone.
    private var placeUntil: CFTimeInterval = 0
    private var placeLink: CADisplayLink?

    private func placeSelection() {
        placeUntil = CACurrentMediaTime() + 0.6
        dropControlAnimations()
        guard placeLink == nil, window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(placeTick))
        link.add(to: .main, forMode: .common)
        placeLink = link
    }

    @objc private func placeTick() {
        dropControlAnimations()
        if CACurrentMediaTime() > placeUntil || window == nil {
            placeLink?.invalidate()
            placeLink = nil
        }
    }

    private func dropControlAnimations() {
        func drop(_ layer: CALayer) {
            layer.removeAllAnimations()
            layer.sublayers?.forEach(drop)
        }
        drop(shelfControl.layer)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { placeSelection() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if CACurrentMediaTime() < placeUntil { dropControlAnimations() }
    }

    func configure(_ content: Content) {
        guard content != self.content else { return }
        self.content = content
        let index = LibraryShelf.allCases.firstIndex(of: content.shelf) ?? 0
        if shelfControl.selectedSegmentIndex != index {
            // Set from the saved shelf, not a tap (a tap has already moved it): placed at once. The
            // iOS 26 control slides even for a selection set in code, so a launch on Books slid
            // across from Novels as if dragged (seen on a phone).
            UIView.performWithoutAnimation {
                shelfControl.selectedSegmentIndex = index
                shelfControl.layoutIfNeeded()
            }
            placeSelection()
        }
        categoryRow.isHidden = content.category == nil
        categoryButton.configuration?.title = content.category
        offlineLabel.isHidden = !content.offline
        noteLabel.text = content.note
        noteLabel.isHidden = content.note == nil
        shelvesHeight?.constant = content.shelves
        shelvesSlot.isHidden = content.shelves == 0
        placeShelves()
    }

    /// The hosted shelves, in the slot only while it has room: left in a slot of no height (the
    /// Novels shelf), their sideways rows were laid out over and over and the app hung.
    private weak var shelves: UIView?

    /// Puts the hosted shelves into this row (the one view moves between reused header rows).
    func attachShelves(_ shelves: UIView) {
        self.shelves = shelves
        placeShelves()
    }

    private func placeShelves() {
        guard let shelves else { return }
        guard (content?.shelves ?? 0) > 0 else {
            if shelves.superview === shelvesSlot { shelves.removeFromSuperview() }
            return
        }
        guard shelves.superview !== shelvesSlot else { return }
        shelves.removeFromSuperview()
        shelves.translatesAutoresizingMaskIntoConstraints = false
        shelvesSlot.addSubview(shelves)
        NSLayoutConstraint.activate([
            shelves.topAnchor.constraint(equalTo: shelvesSlot.topAnchor),
            shelves.bottomAnchor.constraint(equalTo: shelvesSlot.bottomAnchor),
            shelves.leadingAnchor.constraint(equalTo: shelvesSlot.leadingAnchor),
            shelves.trailingAnchor.constraint(equalTo: shelvesSlot.trailingAnchor),
        ])
    }
}
