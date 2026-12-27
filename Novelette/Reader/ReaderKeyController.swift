import UIKit

/// The keyboard for a reader's pages: arrows and the space bar move through the chapter, ⌘ with an
/// arrow changes chapter, ⌘F finds, ⌘T, ⌘, and ⌘+ reach the controls, ⌘[, ⌘W or Escape closes. iPadOS lists them when ⌘ is held.
class ReaderKeyController: UIViewController, FindsWords {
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

    /// A definition hangs from its words, and goes with them. In a phone's width it is a sheet, which stays.
    var definesBeside: Bool { EditMenu.onlyOurs && traitCollection.horizontalSizeClass == .regular }

    /// Nothing is typed on a page. While it had the keys, opening the bar's menu brought the keyboard
    /// up behind it: a menu counts as presented, so whether the page itself has the keys decides.
    /// A field in what the page presents looks up here for its keyboard, and gets the usual one.
    override var inputView: UIView? { !finding && (isFirstResponder || presentedViewController == nil) ? noKeyboard : nil }
    private let noKeyboard = UIView()

    // MARK: Find in Chapter

    /// The chapter on show and its text, as laid out; nil while there is none.
    var findable: (chapter: String, text: NSString)? { nil }
    /// The first character on show.
    var firstShown: Int { 0 }
    /// Goes to words found, unless they are in view, and marks them; nil unmarks.
    func show(found range: NSRange?) {}

    private lazy var finder = UIFindInteraction(sessionDelegate: self)
    /// The system's Find bar is up.
    private var finding = false

    func find() {
        guard findable != nil else { return }
        if finder.view == nil { view.addInteraction(finder) }
        hideControls()
        finder.presentFindNavigator(showingReplace: false)
    }

    /// A tap on the page puts the bar away, and does nothing else.
    func endFind() -> Bool {
        guard finding else { return false }
        finder.dismissFindNavigator()
        return true
    }

    fileprivate func began() { finding = true }
    fileprivate func ended() {
        finding = false
        show(found: nil)
        // Its field had the keys.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.presentedViewController == nil, self.view.window != nil else { return }
            self.becomeFirstResponder()
        }
    }

    /// The left and right arrows follow the page, so they swap when reading right to left.
    var readsRightToLeft: Bool { false }
    /// A page, or a screenful.
    func keyPage(forward: Bool) {}
    /// The up and down arrows.
    func keyLine(forward: Bool) { keyPage(forward: forward) }

    /// A panel, or a word's definition, has the keys while it is open.
    private var hasKeys: Bool { presentedViewController == nil && !model.showSettings && !model.showChapters }

    var canFind: Bool { hasKeys }

    /// ⌘F as the system's own Find (see AppDelegate).
    override func find(_ sender: Any?) {
        PerfProbe.shared.key("system find")
        if hasKeys { find() }
    }

    override var keyCommands: [UIKeyCommand]? {
        // What is typed in the Find bar is typed there; only its own two are kept.
        if finding {
            return [UIKeyCommand(title: "Find Next", action: #selector(keyFindNext), input: "g", modifierFlags: .command),
                    UIKeyCommand(title: "Find Previous", action: #selector(keyFindPrevious), input: "g", modifierFlags: [.command, .shift])]
        }
        guard hasKeys else { return nil }
        let forward = readsRightToLeft ? UIKeyCommand.inputLeftArrow : UIKeyCommand.inputRightArrow
        let back = readsRightToLeft ? UIKeyCommand.inputRightArrow : UIKeyCommand.inputLeftArrow
        var commands = [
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
        if findable != nil {
            commands.append(UIKeyCommand(title: "Find in Chapter", action: #selector(keyFind), input: "f", modifierFlags: .command))
        }
        commands += ReaderPanelKeys.commands(contents: "Chapters", #selector(keyContents), settings: #selector(keySettings),
                                             larger: #selector(keyLarger), smaller: #selector(keySmaller))
        // Otherwise the text view and iPadOS's focus movement take the arrows and the space bar.
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    fileprivate func hideControls() { if model.chromeVisible { model.chromeVisible = false } }

    @objc private func keyNextPage() { hideControls(); keyPage(forward: true) }
    @objc private func keyPreviousPage() { hideControls(); keyPage(forward: false) }
    @objc private func keyDown() { hideControls(); keyLine(forward: true) }
    @objc private func keyUp() { hideControls(); keyLine(forward: false) }
    @objc private func keyNextChapter() { Task { await model.next() } }
    @objc private func keyPreviousChapter() { Task { await model.previous() } }
    @objc private func keyClose() { PerfProbe.shared.key("page close"); model.leave?() }
    @objc private func keyFind() { PerfProbe.shared.key("page find"); find() }
    @objc private func keyFindNext() { finder.findNext() }
    @objc private func keyFindPrevious() { finder.findPrevious() }
    @objc private func keyContents() { model.showChapters = true }
    @objc private func keyLarger() { model.app.reader.fontSize = model.app.reader.fontSize(stepped: 1) }
    @objc private func keySmaller() { model.app.reader.fontSize = model.app.reader.fontSize(stepped: -1) }
    @objc private func keySettings() {
        // On iPad they hang from their button, which has to be there first.
        let shown = model.chromeVisible
        model.chromeVisible = true
        DispatchQueue.main.asyncAfter(deadline: .now() + (shown ? 0 : 0.4)) { [weak self] in
            guard let self, self.presentedViewController == nil else { return }
            self.model.showSettings = true
        }
    }
    @objc private func keyEscape() {
        switch PageEscape.first(words: dragOwner == .words, look: model.look != nil, card: model.trouble != nil) {
        case .words: letGoOfWords()
        case .look: Task { await model.backToPlace() }
        case .card: model.forgetTrouble()
        case .close: model.leave?()
        }
    }
}

/// The keys to a reader's controls, the same in both readers.
@MainActor
enum ReaderPanelKeys {
    static func commands(contents: String?, _ contentsAction: Selector, settings: Selector, larger: Selector, smaller: Selector) -> [UIKeyCommand] {
        var commands = [
            UIKeyCommand(title: "Reading Settings", action: settings, input: ",", modifierFlags: .command),
            UIKeyCommand(title: "Larger Text", action: larger, input: "+", modifierFlags: .command),
            // The same key without Shift.
            UIKeyCommand(action: larger, input: "=", modifierFlags: .command),
            UIKeyCommand(title: "Smaller Text", action: smaller, input: "-", modifierFlags: .command),
        ]
        if let contents { commands.insert(UIKeyCommand(title: contents, action: contentsAction, input: "t", modifierFlags: .command), at: 0) }
        return commands
    }
}

extension ReaderKeyController: UIFindInteractionDelegate {
    func findInteraction(_ interaction: UIFindInteraction, sessionFor view: UIView) -> UIFindSession? { ChapterFindSession(page: self) }
    func findInteraction(_ interaction: UIFindInteraction, didBegin session: UIFindSession) { began() }
    func findInteraction(_ interaction: UIFindInteraction, didEnd session: UIFindSession) { ended() }
}

/// The system's Find bar over a chapter: its count and arrows, on either reader's page.
private final class ChapterFindSession: UIFindSession {
    private weak var page: ReaderKeyController?
    /// Where the page stood as the bar came up: every word typed is looked for from there on.
    private let origin: (chapter: String, place: Int)
    private var chapter: String
    private var query = ""
    private var options: UITextSearchOptions?
    private var found: [NSRange] = []
    private var at: Int?

    init(page: ReaderKeyController) {
        self.page = page
        origin = (page.findable?.chapter ?? "", page.firstShown)
        chapter = origin.chapter
        super.init()
    }

    override var resultCount: Int { found.count }
    override var highlightedResultIndex: Int { at ?? NSNotFound }
    override var supportsReplacement: Bool { false }

    override func performSearch(query: String, options: UITextSearchOptions?) {
        (self.query, self.options) = (query, options)
        look()
        at = ChapterFind.start(at: chapter == origin.chapter ? origin.place : 0, in: found)
        page?.show(found: at.map { found[$0] })
    }

    override func highlightNextResult(in direction: UITextStorageDirection) {
        // A swipe can have gone on to another chapter meanwhile.
        if page?.findable?.chapter != chapter { look() }
        at = ChapterFind.step(from: at, forward: direction == .forward, count: found.count)
        page?.show(found: at.map { found[$0] })
    }

    override func invalidateFoundResults() {
        (found, at) = ([], nil)
        page?.show(found: nil)
    }

    private func look() {
        guard let here = page?.findable else { (found, at) = ([], nil); return }
        (chapter, at) = (here.chapter, nil)
        let words: ChapterFind.Words
        switch options?.wordMatchMethod {
        case .fullWord?: words = .whole
        case .startsWith?: words = .starting
        default: words = .anywhere
        }
        found = ChapterFind.ranges(of: query, in: here.text, options: options?.stringCompareOptions ?? [.caseInsensitive, .diacriticInsensitive], words: words)
    }
}
