import SwiftUI

// A series' "story so far": the earlier volumes' recaps and one combined account, offered on a
// later volume's page, in its reader's menu, and when it is opened with nothing of its own to
// recap. The server only ever sends the EARLIER volumes, never the book itself.

/// The row on a later volume's page, as Books puts a series' other books on a book's page.
struct StorySoFarRow: View {
    let recap: SeriesRecap
    let open: () -> Void

    var body: some View {
        let ready = SeriesLogic.state(recap) == .ready
        Button(action: open) {
            HStack(spacing: 14) {
                Image(systemName: "books.vertical")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("The Story So Far").font(.body.weight(.semibold)).foregroundStyle(.primary)
                    Text(subtitle(ready: ready)).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if ready { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!ready)
        .accessibilityIdentifier("bookdetail.story")
    }

    private func subtitle(ready: Bool) -> String {
        let what = [SeriesLogic.covered(recap), recap.series.map { "of \($0.title)" }].compactMap { $0 }.joined(separator: " ")
        if !ready { return [what, "Being written…"].filter { !$0.isEmpty }.joined(separator: " · ") }
        return [what, "Summarized by AI"].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// The story so far, then each earlier book's own recap, a book per row.
struct SeriesStoryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    let recap: SeriesRecap

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if let story = recap.storySoFar, SeriesLogic.hasStory(recap) {
                        Section {
                            Text(story.text)
                                .font(.body)
                                .lineSpacing(3)
                                .padding(.vertical, 4)
                                .textSelection(.enabled)
                                .accessibilityIdentifier("story.text")
                        } footer: {
                            Text(RecapLogic.attribution(story.model) + " from the earlier books, as far as you read them.")
                        }
                    }
                    Section {
                        ForEach(Array((recap.items ?? []).enumerated()), id: \.offset) { _, volume in
                            if volume.isReady {
                                NavigationLink { VolumeRecapView(volume: volume) } label: { row(volume) }
                            } else {
                                row(volume)
                            }
                        }
                    } header: {
                        Text("Book by Book")
                    } footer: {
                        if (recap.items ?? []).contains(where: { !$0.isReady }) {
                            Text("Recaps marked “Being written…” appear after the next AI run.")
                        }
                    }
                }
                .readerCards()
            }
            .navigationTitle("The Story So Far")
            .modifier(StorySubtitle(text: SeriesLogic.placement(recap)))
            .navigationBarTitleDisplayMode(.inline)
            .themedBackground()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("story.done") }
            }
        }
        .accessibilityIdentifier("story.sheet")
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
        let coverage = v.partial ? "Up to where you stopped" : "Whole book"
        return [book, v.isReady ? coverage : "Being written…"].compactMap { $0 }.joined(separator: " · ")
    }

    private struct StorySubtitle: ViewModifier {
        let text: String?
        func body(content: Content) -> some View {
            if let text {
                if #available(iOS 26, *) { content.navigationSubtitle(text) } else { content }
            } else {
                content
            }
        }
    }
}

/// One earlier book's recap, to read through.
struct VolumeRecapView: View {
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
        .navigationTitle(volume.title)
        .navigationBarTitleDisplayMode(.inline)
        .themedBackground()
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
                    Button(action: close) {
                        Image(systemName: "xmark").font(.footnote.weight(.semibold))
                    }
                    .glassButton()
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("seriesoffer.close")
                }
                Text(neverRead ? "Before you start, catch up on \(SeriesLogic.covered(recap) ?? "the earlier books")."
                               : "Catch up on the story so far.")
                    .font(.callout)
                Button(action: read) {
                    Text("Read the Story So Far").frame(maxWidth: .infinity).padding(.vertical, 2)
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
