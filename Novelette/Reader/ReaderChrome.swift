import SwiftUI

/// The reader's controls as standard bars, shared by the chapter reader and the book reader:
/// close, contents, settings along the top with the title; previous, progress, next along
/// the bottom, as in Apple Books. The system draws and animates the bars.
struct ReaderToolbar: ToolbarContent {
    struct IDs {
        var close: String
        var contents: String
        var settings: String
        var previous: String
        var next: String
    }

    /// On iPad (regular width) the contents and settings open as popovers from their
    /// buttons, as in Apple Books; on iPhone each screen shows them as sheets instead.
    struct Popovers {
        var contentsShown: Binding<Bool>
        var contents: () -> AnyView
        var settingsShown: Binding<Bool>
        var settings: () -> AnyView
    }

    /// More tools in a menu after the settings button (the book's AI tools), with a popover
    /// that hangs from it on iPad.
    struct More {
        var id: String
        var items: () -> AnyView
        var popoverShown: Binding<Bool>?
        var popover: () -> AnyView = { AnyView(EmptyView()) }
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
    var more: More?

    private var tint: Color { Color(palette.text) }

    @ToolbarContentBuilder
    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            ReaderCloseButton(action: close)
                .tint(tint)
                .accessibilityIdentifier(ids.close)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button(action: contents) {
                Label(contentsLabel, systemImage: "list.bullet")
            }
            .tint(tint)
            .disabled(contentsDisabled)
            .accessibilityIdentifier(ids.contents)
            .popover(isPresented: popovers?.contentsShown ?? .constant(false), arrowEdge: .top) {
                popovers?.contents().frame(idealWidth: 420, idealHeight: 640).readerPanelScheme(palette).readerSheetSurface(palette)
            }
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
            .popover(isPresented: popovers?.settingsShown ?? .constant(false), arrowEdge: .top) {
                popovers?.settings().frame(idealWidth: 400, idealHeight: 700).readerPanelScheme(palette).readerSheetSurface(palette)
            }
            if let catchUp {
                Button(action: catchUp) {
                    Label("Catch Up", systemImage: "signpost.right")
                }
                .tint(tint)
                .accessibilityIdentifier("book.catchup")
            }
            if let more {
                Menu {
                    more.items()
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .tint(tint)
                .accessibilityIdentifier(more.id)
                .popover(isPresented: more.popoverShown ?? .constant(false), arrowEdge: .top) {
                    more.popover().frame(idealWidth: 420, idealHeight: 640).readerPanelScheme(palette).readerSheetSurface(palette)
                }
            }
        }
        ToolbarItemGroup(placement: .bottomBar) {
            Button(action: previous) {
                if chapterButtons { ChapterButtonLabel(title: "Previous Chapter", icon: "chevron.left.to.line", leading: true) } else { Label("Previous", systemImage: "chevron.left") }
            }
            .tint(tint)
            .disabled(!canGoPrevious)
            .accessibilityIdentifier(ids.previous)
            Spacer()
            readout
            Spacer()
            Button(action: next) {
                if chapterButtons { ChapterButtonLabel(title: "Next Chapter", icon: "chevron.right.to.line", leading: false) } else { Label("Next", systemImage: "chevron.right") }
            }
            .tint(tint)
            .disabled(!canGoNext)
            .accessibilityIdentifier(ids.next)
        }
    }
}

/// In words on iPad, where there is room; on iPhone the arrows stop at a line, as at a chapter's edge.
private struct ChapterButtonLabel: View {
    let title: String
    let icon: String
    let leading: Bool

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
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
                Text(text).font(.footnote.monospacedDigit())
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
    let palette: ReaderPalette

    private var subtitle: String {
        [detail, offline ? "Downloaded copy" : nil].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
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

    /// A sheet with a page's worth in it is as large as a page on iPad, not a small form.
    @ViewBuilder func pageSheet(_ on: Bool = true) -> some View {
        if #available(iOS 18, *), on { presentationSizing(.page) } else { self }
    }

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
