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
        /// What is being downloaded, at the end of that row.
        var pill: DownloadPill?
        var offline: Bool
        var note: String?
        /// Room for the AI shelves under the row (0 for none); the shelves are SwiftUI, sized ahead.
        var shelves: CGFloat = 0
    }

    let shelfControl = UISegmentedControl(items: LibraryShelf.allCases.map(\.rawValue))
    let categoryButton: UIButton = CategoryButton(configuration: .plain())
    private let categoryRow = UIView()
    private let pill = PillButton(configuration: .tinted())
    private var besidePill: NSLayoutConstraint?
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
    var onDownloads: (() -> Void)?

    /// The shelf a new header starts on. UIKit puts a new header in the window before its
    /// registration configures it (traced at launch), so a header made with no selection showed
    /// none for a frame and then slid its pill over to Books; made with it, there is nothing to slide.
    static var startingShelf: LibraryShelf = .novels

    override init(frame: CGRect) {
        super.init(frame: frame)
        shelfControl.selectedSegmentIndex = LibraryShelf.allCases.firstIndex(of: Self.startingShelf) ?? 0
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
        categoryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        categoryButton.showsMenuAsPrimaryAction = true
        categoryButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            done(self?.categoryItems?() ?? [])
        }])
        categoryButton.accessibilityIdentifier = "library.category"
        categoryButton.translatesAutoresizingMaskIntoConstraints = false
        categoryRow.addSubview(categoryButton)

        pill.configuration?.cornerStyle = .capsule
        pill.configuration?.imagePadding = 5
        pill.configuration?.contentInsets = .init(top: 6, leading: 10, bottom: 6, trailing: 12)
        pill.configuration?.preferredSymbolConfigurationForImage = .init(textStyle: .subheadline)
        pill.configuration?.titleLineBreakMode = .byTruncatingTail
        pill.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            // Digits of one width, so that it doesn't twitch as it counts.
            attributes.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .monospacedDigitSystemFont(ofSize: 15, weight: .medium))
            return attributes
        }
        pill.addAction(UIAction { [weak self] _ in self?.onDownloads?() }, for: .touchUpInside)
        pill.accessibilityIdentifier = "library.downloads"
        pill.accessibilityHint = "Opens Downloads"
        pill.isHidden = true
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.setContentCompressionResistancePriority(.required, for: .horizontal)
        categoryRow.addSubview(pill)
        besidePill = categoryButton.trailingAnchor.constraint(lessThanOrEqualTo: pill.leadingAnchor, constant: -12)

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
        // Below required, so the stack's own zero height for a hidden row wins while growing for large text.
        let rowHeight = categoryRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        rowHeight.priority = .defaultHigh
        let categoryTop = categoryButton.topAnchor.constraint(greaterThanOrEqualTo: categoryRow.topAnchor)
        categoryTop.priority = UILayoutPriority(rawValue: 749)
        let categoryBottom = categoryButton.bottomAnchor.constraint(lessThanOrEqualTo: categoryRow.bottomAnchor)
        categoryBottom.priority = UILayoutPriority(rawValue: 749)
        let pillTop = pill.topAnchor.constraint(greaterThanOrEqualTo: categoryRow.topAnchor)
        pillTop.priority = UILayoutPriority(rawValue: 749)
        shelvesSlot.translatesAutoresizingMaskIntoConstraints = false
        // Nothing drawn outside it while its height catches up with the shelves.
        shelvesSlot.clipsToBounds = true
        addSubview(shelvesSlot)
        let slotHeight = shelvesSlot.heightAnchor.constraint(equalToConstant: 0)
        shelvesHeight = slotHeight
        NSLayoutConstraint.activate([
            rowHeight,
            categoryTop,
            categoryBottom,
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
            pill.trailingAnchor.constraint(equalTo: categoryRow.trailingAnchor),
            pill.centerYAnchor.constraint(equalTo: categoryRow.centerYAnchor),
            pill.leadingAnchor.constraint(greaterThanOrEqualTo: categoryRow.leadingAnchor),
            pillTop,
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    // The picker's selection placed, not slid. The iOS 26 control animates its pill to a selection
    // set in code even inside performWithoutAnimation, and dropping the control's layer animations
    // did not stop it (recorded frame by frame: the pill still glided in from the left at launch).
    // The pill was first laid out while the header had no width yet, then followed it to the real
    // one; so the header is laid out at its real width before the selection is set, and the control
    // is laid out again without animation whenever its width changes.
    private var controlWidth: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        if shelfControl.bounds.width != controlWidth {
            controlWidth = shelfControl.bounds.width
            UIView.performWithoutAnimation {
                shelfControl.setNeedsLayout()
                shelfControl.layoutIfNeeded()
            }
        }
        PickerTrace.shared.note(self, "layout")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { PickerTrace.shared.start(self) }
    }

    func invalidateTextSizes() {
        categoryButton.setNeedsUpdateConfiguration()
        categoryButton.invalidateIntrinsicContentSize()
        pill.setNeedsUpdateConfiguration()
        pill.invalidateIntrinsicContentSize()
    }

    func configure(_ content: Content) {
        guard content != self.content else { return }
        self.content = content
        let index = LibraryShelf.allCases.firstIndex(of: content.shelf) ?? 0
        if shelfControl.selectedSegmentIndex != index {
            // Set from the saved shelf, not a tap (a tap has already moved it): placed at once. The
            // iOS 26 control slides even for a selection set in code, so a launch on Books slid
            // across from Novels as if dragged (seen on a phone).
            PickerTrace.shared.note(self, "configure")
            UIView.performWithoutAnimation {
                if bounds.width > 0 { layoutIfNeeded() }
                shelfControl.selectedSegmentIndex = index
                shelfControl.layoutIfNeeded()
            }
        }
        categoryRow.isHidden = content.category == nil && content.pill == nil
        categoryButton.isHidden = content.category == nil
        pill.isHidden = content.pill == nil
        besidePill?.isActive = content.pill != nil
        if let shown = content.pill {
            pill.configuration?.title = shown.text
            pill.configuration?.image = UIImage(systemName: shown.symbol)
            pill.accessibilityLabel = shown.spoken
        }
        if categoryButton.configuration?.title != content.category {
            categoryButton.configuration?.title = content.category
            categoryButton.invalidateIntrinsicContentSize()
        }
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

/// As wide as its words. The row is there before the categories are, and a title that came later was
/// now and then drawn in the width of the chevron alone ("ove" of "All Novels", seen on an iPad).
private final class CategoryButton: UIButton {
    private var asked: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        let needed = intrinsicContentSize.width
        // Asked once for each width: a title too long for the row stays cut short.
        guard bounds.width + 0.5 < needed, needed != asked else { return }
        asked = needed
        invalidateIntrinsicContentSize()
    }
}

/// Smaller to the eye than to the finger.
private final class PillButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: min(0, (bounds.width - 44) / 2), dy: min(0, (bounds.height - 44) / 2)).contains(point)
    }
}

/// With -pickerTrace (tours only): the picker's parts, frame by frame for a moment after it first
/// shows, read by a tour through the Library's metrics probe.
@MainActor final class PickerTrace: NSObject {
    static let shared = PickerTrace()
    private let enabled = ProcessInfo.processInfo.arguments.contains("-pickerTrace")
    private(set) var text = ""
    private var last = ""
    private var link: CADisplayLink?
    private var until: CFTimeInterval = 0
    private var started: CFTimeInterval = 0
    private weak var header: LibraryHeaderView?
    /// Shows the text (the Library's metrics probe) once the frames are in.
    var onDone: (() -> Void)?

    func start(_ header: LibraryHeaderView) {
        guard enabled, link == nil, text.count < 4000 else { return }
        self.header = header
        if started == 0 { started = CACurrentMediaTime() }
        until = CACurrentMediaTime() + 1.5
        note(header, "window")
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        if let header { note(header, "f") }
        if CACurrentMediaTime() > until || header == nil { link?.invalidate(); link = nil; onDone?() }
    }

    func note(_ header: LibraryHeaderView, _ event: String) {
        guard enabled, text.count < 4000, header.window != nil || event == "configure" else { return }
        if started == 0 { started = CACurrentMediaTime() }
        let control = header.shelfControl
        func r(_ v: CGFloat) -> String { String(format: "%.0f", v) }
        let parts = control.subviews.map { view -> String in
            let name = String(describing: type(of: view)).replacingOccurrences(of: "UISegment", with: "")
            let shown = view.layer.presentation()?.frame ?? view.frame
            let anims = view.layer.animationKeys()?.count ?? 0
            return "\(name.prefix(14))@\(r(view.frame.minX)),\(r(view.frame.width))~\(r(shown.minX))a\(anims)"
        }.joined(separator: " ")
        let line = "w\(r(header.bounds.width)) cw\(r(control.bounds.width)) s\(control.selectedSegmentIndex) win\(header.window != nil ? 1 : 0) \(parts)"
        guard line != last else { return }
        last = line
        text += "[\(Int((CACurrentMediaTime() - started) * 1000))ms \(event)] \(line) "
    }
}
