import UIKit

/// The keyboard for a reader's pages: arrows and the space bar move through the chapter, ⌘ with an
/// arrow changes chapter, ⌘[, ⌘W or Escape closes. iPadOS lists them when ⌘ is held.
class ReaderKeyController: UIViewController {
    let model: ReaderModel

    init(model: ReaderModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        // Nor the iPad's bar of shortcuts along the bottom.
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
    }

    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        ReaderSwipeClose.owner = { [weak self] in self?.dragOwner ?? .nobody }
    }

    /// What a drag down on the page is, when it isn't to close the reader.
    var dragOwner: ReaderSwipeClose.Owner { .nobody }

    /// The words selected are let go of.
    func letGoOfWords() {}

    /// Nothing is typed on a page. While it had the keys, opening the bar's menu brought the keyboard
    /// up behind it: a menu counts as presented, so whether the page itself has the keys decides.
    /// A field in what the page presents looks up here for its keyboard, and gets the usual one.
    override var inputView: UIView? { isFirstResponder || presentedViewController == nil ? noKeyboard : nil }
    private let noKeyboard = UIView()

    /// The left and right arrows follow the page, so they swap when reading right to left.
    var readsRightToLeft: Bool { false }
    /// A page, or a screenful.
    func keyPage(forward: Bool) {}
    /// The up and down arrows.
    func keyLine(forward: Bool) { keyPage(forward: forward) }

    override var keyCommands: [UIKeyCommand]? {
        // A panel, or a word's definition, has the keys while it is open.
        guard presentedViewController == nil, !model.showSettings, !model.showChapters else { return nil }
        let forward = readsRightToLeft ? UIKeyCommand.inputLeftArrow : UIKeyCommand.inputRightArrow
        let back = readsRightToLeft ? UIKeyCommand.inputRightArrow : UIKeyCommand.inputLeftArrow
        let commands = [
            UIKeyCommand(title: "Next Page", action: #selector(keyNextPage), input: forward),
            UIKeyCommand(title: "Previous Page", action: #selector(keyPreviousPage), input: back),
            UIKeyCommand(action: #selector(keyNextPage), input: " "),
            UIKeyCommand(action: #selector(keyPreviousPage), input: " ", modifierFlags: .shift),
            UIKeyCommand(action: #selector(keyNextPage), input: UIKeyCommand.inputPageDown),
            UIKeyCommand(action: #selector(keyPreviousPage), input: UIKeyCommand.inputPageUp),
            UIKeyCommand(action: #selector(keyDown), input: UIKeyCommand.inputDownArrow),
            UIKeyCommand(action: #selector(keyUp), input: UIKeyCommand.inputUpArrow),
            UIKeyCommand(title: "Next Chapter", action: #selector(keyNextChapter), input: forward, modifierFlags: .command),
            UIKeyCommand(title: "Previous Chapter", action: #selector(keyPreviousChapter), input: back, modifierFlags: .command),
            // Back, as in Apple's apps. Escape too, though the simulator never delivers it to the page.
            UIKeyCommand(title: "Close", action: #selector(keyClose), input: "[", modifierFlags: .command),
            UIKeyCommand(action: #selector(keyClose), input: "w", modifierFlags: .command),
            UIKeyCommand(action: #selector(keyEscape), input: UIKeyCommand.inputEscape),
        ]
        // Otherwise the text view and iPadOS's focus movement take the arrows and the space bar.
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    private func hideControls() { if model.chromeVisible { model.chromeVisible = false } }

    @objc private func keyNextPage() { hideControls(); keyPage(forward: true) }
    @objc private func keyPreviousPage() { hideControls(); keyPage(forward: false) }
    @objc private func keyDown() { hideControls(); keyLine(forward: true) }
    @objc private func keyUp() { hideControls(); keyLine(forward: false) }
    @objc private func keyNextChapter() { Task { await model.next() } }
    @objc private func keyPreviousChapter() { Task { await model.previous() } }
    @objc private func keyClose() { model.leave?() }
    @objc private func keyEscape() {
        switch PageEscape.first(words: dragOwner == .words, look: model.look != nil, card: model.trouble != nil) {
        case .words: letGoOfWords()
        case .look: Task { await model.backToPlace() }
        case .card: model.forgetTrouble()
        case .close: model.leave?()
        }
    }
}
