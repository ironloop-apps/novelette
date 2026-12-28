import SwiftUI
import UIKit

/// Escape, ⌘[ and ⌘W while a chapter or a book is still loading, or couldn't be: no page has the keys yet.
/// It takes them as a page does (see ReaderKeyController). With nobody in the reader holding them, it was up
/// to the system where it looked for who closes on ⌘W, and it didn't always come to the reader.
struct ReaderCloseKeys: View {
    let close: () -> Void

    var body: some View {
        Holder(close: close)
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private struct Holder: UIViewControllerRepresentable {
        let close: () -> Void
        func makeUIViewController(context: Context) -> ReaderCloseKeyController { ReaderCloseKeyController() }
        func updateUIViewController(_ controller: ReaderCloseKeyController, context: Context) { controller.close = close }
    }
}

final class ReaderCloseKeyController: UIViewController {
    var close: (() -> Void)?

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    /// Nothing is typed here (see ReaderKeyController).
    override var inputView: UIView? { isFirstResponder ? noKeyboard : nil }
    private let noKeyboard = UIView()

    override var keyCommands: [UIKeyCommand]? {
        // A panel has the keys while it is open.
        guard presentedViewController == nil else { return nil }
        let commands = [
            UIKeyCommand(title: "Close", action: #selector(keyClose), input: "[", modifierFlags: .command),
            UIKeyCommand(action: #selector(keyClose), input: "w", modifierFlags: .command),
            UIKeyCommand(action: #selector(keyClose), input: UIKeyCommand.inputEscape),
        ]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    @objc private func keyClose() { PerfProbe.shared.key("loading close"); close?() }
}

/// The reader's controls as standard bars, shared by the chapter reader and the book reader:
/// close, contents, settings along the top with the title; previous, progress, next along
/// the bottom, as in Apple Books. On a wide iPad only Close stays at the top (see ReaderBar).
/// The system draws and animates the bars.
struct ReaderToolbar: ToolbarContent {
    struct IDs {
        var close: String
        var contents: String
        var settings: String
        var previous: String
        var next: String
    }

    /// On iPad (regular width) the settings open as a popover from their button: the page they
    /// change stays in view. On iPhone each screen shows them as a sheet instead.
    struct Popovers {
        var settingsShown: Binding<Bool>
        var settings: () -> AnyView
    }

    /// More tools in a menu after the settings button (the book's AI tools).
    struct More {
        var id: String
        var items: () -> AnyView
    }

    let palette: ReaderPalette
    let ids: IDs
    var contentsLabel = "Contents"
    var contentsDisabled = false
    var copy: (() -> Void)?
    /// The progress readout between previous and next (a ReaderReadout): its own view, so a
    /// scroll frame redraws the readout rather than the whole reader screen.
    let readout: AnyView
    let canGoPrevious: Bool
    let canGoNext: Bool
    let close: () -> Void
    let contents: () -> Void
    let settings: () -> Void
    let previous: () -> Void
    let next: () -> Void
    /// A book: beside the page number, plain arrows would look like page buttons. These say that
    /// they go to another chapter.
    var chapterButtons = false
    var popovers: Popovers?
    /// Catch Up in the book reader: the way back in is one tap away, not in a menu.
    var catchUp: (() -> Void)?
    /// The book's people, on iPad: one tap too.
    var people: (() -> Void)?
    var more: More?
    /// On a wide iPad, whose top corners no thumb reaches: all but Close stand along the bottom.
    var thumb: ReaderBar.Fit?

    private var tint: Color { Color(palette.text) }

    @ToolbarContentBuilder
    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            ReaderCloseButton(action: close)
                .tint(tint)
                .accessibilityIdentifier(ids.close)
        }
        if let thumb {
            ToolbarItemGroup(placement: .bottomBar) {
                previousButton(words: thumb.words)
                readout
                nextButton(words: thumb.words)
                Spacer()
                tools
            }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) { tools }
            ToolbarItemGroup(placement: .bottomBar) {
                previousButton(words: narrowPad)
                Spacer()
                readout
                Spacer()
                nextButton(words: narrowPad)
            }
        }
    }

    /// An iPad's narrow window, where nothing but the readout stands between the two.
    private var narrowPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// How many there are, for the room they take.
    static func toolCount(copy: Bool = false, catchUp: Bool = false, people: Bool = false, more: Bool) -> Int {
        2 + [copy, catchUp, people, more].filter { $0 }.count
    }

    @ViewBuilder private var tools: some View {
        Button(action: contents) {
            Label(contentsLabel, systemImage: "list.bullet")
        }
        .tint(tint)
        .disabled(contentsDisabled)
        .accessibilityIdentifier(ids.contents)
        if let copy {
            Button(action: copy) {
                Label("Copy Text", systemImage: "doc.on.doc")
            }
            .tint(tint)
            .accessibilityIdentifier("reader.copy")
        }
        Button(action: settings) {
            Label("Reading Settings", systemImage: "textformat.size")
        }
        .tint(tint)
        .accessibilityIdentifier(ids.settings)
        .popover(isPresented: popovers?.settingsShown ?? .constant(false), arrowEdge: thumb == nil ? .top : .bottom) {
            popovers?.settings().closesByDrag(fromBar: true).frame(idealWidth: 400, idealHeight: 700).readerPanelScheme(palette).modifier(PlainOr(palette: palette))
        }
        if let catchUp {
            Button(action: catchUp) {
                Label("Catch Up", systemImage: "signpost.right")
            }
            .tint(tint)
            .accessibilityIdentifier("book.catchup")
        }
        if let people {
            Button(action: people) {
                Label("People", systemImage: BookAction.who.icon)
            }
            .tint(tint)
            .accessibilityIdentifier("book.people")
        }
        if let more {
            Menu {
                more.items()
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .tint(tint)
            .accessibilityIdentifier(more.id)
        }
    }

    private func previousButton(words: Bool) -> some View {
        Button(action: previous) {
            if chapterButtons { ChapterButtonLabel(title: "Previous Chapter", icon: "chevron.left.to.line", leading: true, words: words) } else { Label("Previous", systemImage: "chevron.left") }
        }
        .tint(tint)
        .disabled(!canGoPrevious)
        .accessibilityIdentifier(ids.previous)
    }

    private func nextButton(words: Bool) -> some View {
        Button(action: next) {
            if chapterButtons { ChapterButtonLabel(title: "Next Chapter", icon: "chevron.right.to.line", leading: false, words: words) } else { Label("Next", systemImage: "chevron.right") }
        }
        .tint(tint)
        .disabled(!canGoNext)
        .accessibilityIdentifier(ids.next)
    }
}

/// In words on iPad, where there is room; else the arrows stop at a line, as at a chapter's edge.
private struct ChapterButtonLabel: View {
    let title: String
    let icon: String
    let leading: Bool
    let words: Bool

    var body: some View {
        if words {
            HStack(spacing: 5) {
                if leading { Image(systemName: icon) }
                Text(title).font(.footnote.weight(.medium))
                if !leading { Image(systemName: icon) }
            }
            .accessibilityElement(children: .combine)
        } else {
            Label(title, systemImage: icon)
        }
    }
}

/// When the reader's controls put themselves away.
@MainActor
enum ReaderAutoHide {
    /// Waits out the quiet time; true if the controls should then hide. Time with a menu open
    /// doesn't count: hiding the bar under its own open menu left the buttons to be drawn late
    /// when the controls came back.
    static func wait(_ seconds: Double) async -> Bool {
        PointerWatch.shared.start()
        var quiet = 0.0
        while quiet < seconds {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return false }
            quiet = menuOpen || PointerWatch.shared.overBars ? 0 : quiet + 0.25
        }
        return true
    }

    /// SwiftUI doesn't say when a Menu is open; the system shows it in a container of its own
    /// over the window's content.
    static var menuOpen: Bool {
        func holds(_ view: UIView, _ depth: Int) -> Bool {
            if NSStringFromClass(type(of: view)).contains("ContextMenu") { return true }
            return depth > 0 && view.subviews.contains { holds($0, depth - 1) }
        }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .contains { holds($0, 2) }
    }
}

/// Where a trackpad's or mouse's pointer rests, so the controls don't slide away from under it.
@MainActor
final class PointerWatch: NSObject, UIGestureRecognizerDelegate {
    static let shared = PointerWatch()
    private weak var window: UIWindow?
    private var point: CGPoint?
    private var movedAt = Date.distantPast

    /// Listens on the window: the bars are the system's, over anything the reader draws.
    func start() {
        guard let key = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first,
              key !== window else { return }
        window = key
        point = nil
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        hover.delegate = self
        hover.cancelsTouchesInView = false
        key.addGestureRecognizer(hover)
    }

    @objc private func hovered(_ hover: UIHoverGestureRecognizer) {
        switch hover.state {
        case .began, .changed:
            point = hover.location(in: hover.view)
            movedAt = Date()
        default:
            point = nil
        }
    }

    /// Over the top or bottom bar. For a minute at most: a pointer left there and forgotten
    /// must not keep the controls up over the page.
    var overBars: Bool {
        guard let window, let point, Date().timeIntervalSince(movedAt) < 60 else { return false }
        return point.y < window.safeAreaInsets.top + 60 || point.y > window.bounds.height - window.safeAreaInsets.bottom - 60
    }

    nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// The progress readout in the bottom bar, or a short message in its place for a moment,
/// as Mail shows its status there.
struct ReaderReadout: View {
    let palette: ReaderPalette
    let text: String
    let id: String
    var notice: String?
    /// A second line under it: a good place to stop.
    var detail: String?
    /// Tapping the readout cycles what it shows, where there is a choice.
    var tap: (() -> Void)?

    var body: some View {
        if let notice {
            Text(notice)
                .font(.footnote)
                .foregroundStyle(Color(palette.text))
                .lineLimit(1)
                .accessibilityIdentifier("reader.notice")
        } else if let tap {
            Button(action: tap) {
                if let detail {
                    VStack(spacing: 0) {
                        Text(text).font(.footnote.monospacedDigit())
                        Text(detail).font(.caption2.monospacedDigit())
                    }
                    .lineLimit(1)
                } else {
                    Text(text).font(.footnote.monospacedDigit())
                }
            }
            .tint(Color(palette.secondary))
            .accessibilityIdentifier(id)
        } else {
            Text(text)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Color(palette.secondary))
                .accessibilityIdentifier(id)
        }
    }
}

/// The system close button on iOS 26; before it, the standard xmark bar button.
struct ReaderCloseButton: View {
    let action: () -> Void

    var body: some View {
        if #available(iOS 26, *) {
            Button(role: .close, action: action)
        } else {
            Button(action: action) {
                Label("Close", systemImage: "xmark")
            }
        }
    }
}

/// The novel or book as the bar's title and the chapter or section under it: the system
/// subtitle on iOS 26, a two-line title before it.
struct ReaderTitle: ViewModifier {
    let title: String
    let detail: String?
    var offline = false
    /// The page isn't being kept: said here while the bar is over the margin that says it otherwise.
    var looking = false
    let palette: ReaderPalette

    private var subtitle: String {
        [looking ? "Just looking" : nil, detail, offline ? "Downloaded copy" : nil].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
        } else {
            content
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color(palette.text))
                            if !subtitle.isEmpty {
                                Text(subtitle).font(.caption).foregroundStyle(Color(palette.secondary))
                            }
                        }
                        .lineLimit(1)
                    }
                }
        }
    }
}

extension EnvironmentValues {
    /// The page's colour inside a reader's sheet or popover; nil anywhere else.
    @Entry var readerSurface: Color? = nil
    /// The colour of the groups on it, a shade off the page; white cards on sepia looked pasted on.
    @Entry var readerCard: Color? = nil
}

struct ReaderSurfaceInside: ViewModifier {
    @Environment(\.readerSurface) private var surface
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(surface == nil ? .automatic : .hidden)
            .background { if let surface { surface.ignoresSafeArea() } }
    }
}

/// A search or question field's bar at a sheet's edge.
struct ReaderFieldBar: ViewModifier {
    @Environment(\.readerSurface) private var surface
    func body(content: Content) -> some View {
        content.background(surface.map(AnyShapeStyle.init) ?? AnyShapeStyle(.bar))
    }
}

struct ReaderCards: ViewModifier {
    @Environment(\.readerCard) private var card
    func body(content: Content) -> some View { content.listRowBackground(card) }
}

extension View {
    /// A panel the reader presents (popover or sheet) in the page's light or dark. Presented
    /// panels take the window's style, which is the app's (often dark), not the page's
    /// (sepia reads light), since the readers are hosted by UIKit.
    func readerPanelScheme(_ palette: ReaderPalette) -> some View {
        preferredColorScheme(palette.isDark ? .dark : .light)
    }

    /// A reader sheet's surface in the page's colour at every height. Left to the system, a
    /// half-height sheet is glass tinted by the page and a full-height one opaque white, so
    /// pulling People up over sepia swapped one for the other mid-drag (seen on a phone).
    /// The sheet's own content paints it too (`readerSurfaceInside`): a navigation stack can
    /// put its opaque white over whatever is behind it once the sheet is full height.
    func readerSheetSurface(_ palette: ReaderPalette) -> some View {
        scrollContentBackground(.hidden)
            .background(Color(palette.background).ignoresSafeArea())
            .presentationBackground(Color(palette.background))
            .environment(\.readerSurface, Color(palette.background))
            .environment(\.readerCard, Color(palette.element))
    }

    /// The rows of a list a reader presents, on the page's own shade; the system's elsewhere.
    func readerCards() -> some View { modifier(ReaderCards()) }

    /// The bar behind a field pinned to a sheet's edge: the page's colour, or the system's bar.
    func readerFieldBar() -> some View { modifier(ReaderFieldBar()) }

    /// Inside the navigation stack of anything a reader presents as a sheet.
    func readerSurfaceInside() -> some View { modifier(ReaderSurfaceInside()) }

    /// Standard bars in the page's own colours, so Sepia stays sepia and Dark stays dark,
    /// shown and hidden with the reader's controls.
    func readerBars(_ palette: ReaderPalette, visible: Bool) -> some View {
        navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color(palette.background), for: .navigationBar, .bottomBar)
            .toolbarBackground(.visible, for: .navigationBar, .bottomBar)
            .toolbarColorScheme(palette.isDark ? .dark : .light, for: .navigationBar, .bottomBar)
            .toolbar(visible ? .visible : .hidden, for: .navigationBar, .bottomBar)
    }
}

/// The reading progress along the foot of the page while the controls are hidden, where
/// the Progress bar setting is on.
struct ReaderProgressLine: View {
    let palette: ReaderPalette
    let progress: Double

    var body: some View {
        ProgressView(value: min(max(progress, 0), 1))
            .progressViewStyle(.linear)
            .tint(Color(palette.secondary))
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct PlainOr: ViewModifier {
    let palette: ReaderPalette
    func body(content: Content) -> some View {
        if ProcessInfo.processInfo.arguments.contains("-noSurface") { content } else { content.readerSheetSurface(palette) }
    }
}
