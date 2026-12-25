import SwiftUI

// A series' earlier volumes: their recaps and one combined account, on a later volume's page, in
// Catch Up, and offered when the book opens with nothing of its own to recap. The server only ever
// sends the EARLIER volumes, never the book itself.

/// The row on a later volume's page, as Books puts a series' other books on a book's page.
struct EarlierBooksRow: View {
    let recap: SeriesRecap
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                Image(systemName: "books.vertical")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(SeriesLogic.state(recap) == .listed ? CatchUpLogic.Part.earlier.title : "Catch Up").font(.body.weight(.semibold)).foregroundStyle(Color.primary)
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("bookdetail.story")
    }

    private var subtitle: String {
        let what = [SeriesLogic.covered(recap), recap.series.map { "of \($0.title)" }].compactMap { $0 }.joined(separator: " ")
        let how: String = switch SeriesLogic.state(recap) {
        case .ready: "Summarized by AI"
        case .listed: "In your library"
        case .pending, .none: "Being written…"
        }
        return [what, how].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// The story so far, then each earlier book's own recap, a book per row.
struct EarlierBooks: View {
    @Environment(AppModel.self) private var app
    let recap: SeriesRecap
    /// The page of one nothing is told of.
    var open: ((String) -> Void)? = nil

    var body: some View {
        Section {
            if let story = recap.storySoFar, SeriesLogic.hasStory(recap) {
                Text(story.text)
                    .lineSpacing(3)
                    .padding(.vertical, 2)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("story.text")
            }
            ForEach(Array((recap.items ?? []).enumerated()), id: \.offset) { _, volume in
                if volume.isReady {
                    NavigationLink { VolumeRecapView(volume: volume) } label: { row(volume) }
                } else if volume.isListed, let open, let id = volume.publicationId {
                    Button { open(id) } label: { row(volume).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens the book's page")
                } else {
                    row(volume)
                }
            }
        } header: {
            Text(SeriesLogic.placement(recap).map { "Earlier Books · \($0)" } ?? CatchUpLogic.Part.earlier.title).textCase(nil)
        } footer: {
            Text(footnote)
        }
    }

    private var footnote: String {
        if SeriesLogic.state(recap) == .listed { return "What happens in a book is told here once you've read in it." }
        let waiting = (recap.items ?? []).contains { !$0.isReady && !$0.isListed }
        return RecapLogic.attribution(recap.storySoFar?.model ?? recap.items?.first { $0.isReady }?.model) + ", as far as you read them."
            + (waiting ? " The others are still being written." : "")
    }

    private func row(_ volume: SeriesRecap.Volume) -> some View {
        let cover = app.publications.first { $0.id == volume.publicationId }?.cover
        return HStack(spacing: 12) {
            Color.clear.frame(width: 36, height: 54)
                .overlay { CoverImage(url: cover, title: volume.title) }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(volume.title).font(.body).lineLimit(2)
                Text(volumeLine(volume)).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("story.volume.\(volume.publicationId ?? volume.title)")
    }

    private func volumeLine(_ v: SeriesRecap.Volume) -> String {
        let book = SeriesLogic.volumeLabel(v.volume).map { "Book \($0)" }
        if v.isListed { return [book, v.coverage == "full" ? "Finished" : "Not finished"].compactMap { $0 }.joined(separator: " · ") }
        let coverage = v.partial ? "Up to where you stopped" : "Whole book"
        return [book, v.isReady ? coverage : "Being written…"].compactMap { $0 }.joined(separator: " · ")
    }
}

/// One earlier book's recap, to read through.
struct VolumeRecapView: View {
    @Environment(\.readerSurface) private var surface
    let volume: SeriesRecap.Volume

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if volume.partial {
                    Label("Told up to where you stopped reading it.", systemImage: "bookmark")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text(volume.recap ?? "")
                    .font(.body)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("story.volume.text")
                Text(RecapLogic.attribution(volume.model))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding()
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .themedBackground()
        // A pushed page draws its own background, white over sepia otherwise.
        .background { if let surface { surface.ignoresSafeArea() } }
        .navigationTitle(volume.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Over the page when a later volume opens with nothing of its own to recap: a short offer,
/// not the long text itself, which opens in the sheet.
struct SeriesOfferCard: View {
    let recap: SeriesRecap
    let neverRead: Bool
    let read: () -> Void
    let close: () -> Void
    @State private var drag: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    Label(SeriesLogic.placement(recap) ?? "Earlier in the Series", systemImage: "books.vertical")
                        .font(.headline)
                        .lineLimit(2)
                    Spacer()
                    CardCloseButton(id: "seriesoffer.close", action: close)
                }
                Text(neverRead ? "Before you start, read again what happened in \(SeriesLogic.covered(recap) ?? "the earlier books")."
                               : "Read again what happened in the earlier books.")
                    .font(.callout)
                Button(action: read) {
                    Text("Catch Up").frame(maxWidth: .infinity).padding(.vertical, 2)
                }
                .glassProminentButton()
                .accessibilityIdentifier("seriesoffer.read")
                Text("Summarized by AI").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(maxWidth: 620, alignment: .leading)
            .glassSurface(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .offset(y: max(drag, 0))
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { drag = $0.translation.height }
                    .onEnded { value in
                        if value.translation.height > 50 || value.predictedEndTranslation.height > 140 { close() }
                        withAnimation(.snappy) { drag = 0 }
                    }
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("seriesoffer.card")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
