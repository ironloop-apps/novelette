import SwiftUI

/// The controls over a page, shared by the chapter reader and the book reader so both
/// look and behave the same: close, title, contents, settings on top; previous, progress,
/// next along the bottom. Bars take the page colour.
struct ReaderChrome: View {
    struct IDs {
        var close: String
        var contents: String
        var settings: String
        var previous: String
        var next: String
        var progress: String
    }

    let palette: ReaderPalette
    let ids: IDs
    /// Small line above the title: the novel or book.
    let caption: String
    /// The chapter or section on screen.
    let title: String
    var offlineNote: String?
    var contentsLabel = "Contents"
    var contentsDisabled = false
    var copy: (() -> Void)?
    let progress: String
    /// Tapping the progress readout cycles what it shows, where there is a choice.
    var onProgressTap: (() -> Void)?
    let canGoPrevious: Bool
    let canGoNext: Bool
    let close: () -> Void
    let contents: () -> Void
    let settings: () -> Void
    let previous: () -> Void
    let next: () -> Void
    /// On iPad (regular width) the contents and settings open as popovers from their
    /// buttons, as in Apple Books; on iPhone each screen shows them as sheets instead.
    var popovers: Popovers?

    struct Popovers {
        var contentsShown: Binding<Bool>
        var contents: () -> AnyView
        var settingsShown: Binding<Bool>
        var settings: () -> AnyView
    }

    var body: some View {
        if #available(iOS 26, *) { floating } else { bars }
    }

    // MARK: Buttons, shared by both looks

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: "chevron.down").font(.headline).frame(width: 44, height: 44).contentShape(Circle())
        }
        .accessibilityLabel("Close")
        .accessibilityIdentifier(ids.close)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(caption).font(.caption).foregroundStyle(Color(palette.secondary)).lineLimit(1)
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
        }
    }

    private var contentsButton: some View {
        Button(action: contents) {
            Image(systemName: "list.bullet").font(.headline).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .disabled(contentsDisabled)
        .accessibilityLabel(contentsLabel)
        .accessibilityIdentifier(ids.contents)
        .popover(isPresented: popovers?.contentsShown ?? .constant(false), arrowEdge: .top) {
            popovers?.contents().frame(idealWidth: 420, idealHeight: 640)
        }
    }

    @ViewBuilder private var copyButton: some View {
        if let copy {
            Button(action: copy) {
                Image(systemName: "doc.on.doc").font(.headline).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Copy text")
            .accessibilityIdentifier("reader.copy")
        }
    }

    private var settingsButton: some View {
        Button(action: settings) {
            Image(systemName: "textformat.size").font(.headline).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Reading settings")
        .accessibilityIdentifier(ids.settings)
        .popover(isPresented: popovers?.settingsShown ?? .constant(false), arrowEdge: .top) {
            popovers?.settings().frame(idealWidth: 400, idealHeight: 700)
        }
    }

    private var progressReadout: some View {
        Group {
            if let onProgressTap {
                Button(action: onProgressTap) { Text(progress) }.buttonStyle(.plain)
            } else {
                Text(progress)
            }
        }
        .font(.footnote.monospacedDigit())
        .foregroundStyle(Color(palette.secondary))
        .accessibilityIdentifier(ids.progress)
    }

    private var previousButton: some View {
        Button(action: previous) {
            Label("Previous", systemImage: "chevron.left").labelStyle(.iconOnly).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .disabled(!canGoPrevious)
        .accessibilityIdentifier(ids.previous)
    }

    private var nextButton: some View {
        Button(action: next) {
            Label("Next", systemImage: "chevron.right").labelStyle(.iconOnly).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .disabled(!canGoNext)
        .accessibilityIdentifier(ids.next)
    }

    // MARK: iOS 26: floating glass, as in Books

    /// The controls float over the page in glass, as in Apple Books on iOS 26: no bars,
    /// the page runs to the edges, and the glass takes its colour from the page beneath.
    @available(iOS 26, *)
    private var floating: some View {
        VStack(spacing: 0) {
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 10) {
                    closeButton.glassEffect(.regular.interactive(), in: Circle())
                    titleBlock
                        .padding(.horizontal, 16).padding(.vertical, 6)
                        .frame(minHeight: 44)
                        .glassEffect(.regular, in: Capsule())
                    Spacer(minLength: 0)
                    HStack(spacing: 0) {
                        contentsButton
                        copyButton
                        settingsButton
                    }
                    .padding(.horizontal, 4)
                    .glassEffect(.regular.interactive(), in: Capsule())
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)

            // The page shows through: drags scroll or turn it, and a tap on it hides these
            // controls (each reader's page does that), so nothing is caught here.
            Color.clear.allowsHitTesting(false)

            VStack(spacing: 8) {
                if let offlineNote {
                    Label(offlineNote, systemImage: "arrow.down.circle.fill")
                        .font(.caption).foregroundStyle(Color(palette.secondary))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .glassEffect(.regular, in: Capsule())
                }
                HStack {
                    previousButton
                    Spacer()
                    progressReadout
                    Spacer()
                    nextButton
                }
                .padding(.horizontal, 6)
                .frame(maxWidth: 440)
                .glassEffect(.regular.interactive(), in: Capsule())
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }
        .foregroundStyle(Color(palette.text))
    }

    // MARK: Before iOS 26: bars in the page colour

    private var bars: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button(action: close) {
                    Image(systemName: "chevron.down").font(.headline).frame(width: 36, height: 36)
                }
                .accessibilityLabel("Close")
                .accessibilityIdentifier(ids.close)
                VStack(alignment: .leading, spacing: 1) {
                    Text(caption).font(.caption).foregroundStyle(Color(palette.secondary)).lineLimit(1)
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: contents) {
                    Image(systemName: "list.bullet").font(.headline).frame(width: 36, height: 36)
                }
                .disabled(contentsDisabled)
                .accessibilityLabel(contentsLabel)
                .accessibilityIdentifier(ids.contents)
                .popover(isPresented: popovers?.contentsShown ?? .constant(false), arrowEdge: .top) {
                    popovers?.contents().frame(idealWidth: 420, idealHeight: 640)
                }
                if let copy {
                    Button(action: copy) {
                        Image(systemName: "doc.on.doc").font(.headline).frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("Copy text")
                    .accessibilityIdentifier("reader.copy")
                }
                Button(action: settings) {
                    Image(systemName: "textformat.size").font(.headline).frame(width: 36, height: 36)
                }
                .accessibilityLabel("Reading settings")
                .accessibilityIdentifier(ids.settings)
                .popover(isPresented: popovers?.settingsShown ?? .constant(false), arrowEdge: .top) {
                    popovers?.settings().frame(idealWidth: 400, idealHeight: 700)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .readerBar(palette, edge: .top)

            // The page shows through: drags scroll or turn it, and a tap on it hides these
            // controls (each reader's page does that), so nothing is caught here.
            Color.clear.allowsHitTesting(false)

            VStack(spacing: 8) {
                if let offlineNote {
                    Label(offlineNote, systemImage: "arrow.down.circle.fill")
                        .font(.caption).foregroundStyle(Color(palette.secondary))
                }
                HStack {
                    Button(action: previous) {
                        Label("Previous", systemImage: "chevron.left").labelStyle(.iconOnly).frame(width: 44, height: 36)
                    }
                    .disabled(!canGoPrevious)
                    .accessibilityIdentifier(ids.previous)
                    Spacer()
                    Group {
                        if let onProgressTap {
                            Button(action: onProgressTap) { Text(progress) }.buttonStyle(.plain)
                        } else {
                            Text(progress)
                        }
                    }
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Color(palette.secondary))
                    .accessibilityIdentifier(ids.progress)
                    Spacer()
                    Button(action: next) {
                        Label("Next", systemImage: "chevron.right").labelStyle(.iconOnly).frame(width: 44, height: 36)
                    }
                    .disabled(!canGoNext)
                    .accessibilityIdentifier(ids.next)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .readerBar(palette, edge: .bottom)
        }
        .foregroundStyle(Color(palette.text))
    }
}

/// A thin progress line along the foot of the page while the controls are hidden.
struct ReaderProgressLine: View {
    let palette: ReaderPalette
    let progress: Double

    var body: some View {
        VStack {
            Spacer()
            GeometryReader { geo in
                Capsule().fill(Color(palette.secondary).opacity(0.5))
                    .frame(width: max(4, geo.size.width * progress), height: 2)
            }
            .frame(height: 2)
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
        }
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A short message over the page that clears itself.
struct ReaderNotice: View {
    let text: String
    let clear: () -> Void

    var body: some View {
        VStack {
            Spacer()
            Text(text)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 14).padding(.vertical, 9)
                .glassSurface(in: Capsule(), fallback: .thickMaterial)
                .padding(.bottom, 90)
        }
        .task(id: text) {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            clear()
        }
        .allowsHitTesting(false)
    }
}
