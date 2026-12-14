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
                .background(.thickMaterial, in: Capsule())
                .padding(.bottom, 90)
        }
        .task(id: text) {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            clear()
        }
        .allowsHitTesting(false)
    }
}
