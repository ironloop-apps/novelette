import SwiftUI

/// Which book is the next volume. Where the server is sure, that book; else the books by its author that
/// aren't here, to choose from, as a search doesn't say which volume each is. A tap opens the book, where
/// a copy is chosen before anything is downloaded.
struct NextVolumeSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let wanted: WantedVolume
    /// One that has arrived is read from here.
    let open: (Publication) -> Void
    @State private var hits: [HardcoverHit]?
    @State private var offline = false
    @State private var shown: DiscoverBook?
    @State private var sure: DiscoverBook?
    @State private var asksPool = true

    var body: some View {
        if let sure {
            DiscoverBookSheet(book: sure, open: open, others: { self.sure = nil })
        } else {
            list
        }
    }

    private var list: some View {
        NavigationStack {
            List {
                Group {
                    if let hits {
                        let books = SeriesLogic.choices(hits, for: wanted, owned: app.publications)
                        if books.isEmpty { nothing } else { choices(books) }
                        Section {
                            Button { shown = wanted.byName } label: { label(wanted.byName, "Search for “\(wanted.byName.title)”") }
                                .accessibilityIdentifier("volume.byname")
                        } footer: {
                            Text("Looks for copies by the series and the number alone.")
                        }
                    } else if offline {
                        Section {
                            Text("Can't connect right now.").foregroundStyle(.secondary).accessibilityIdentifier("volume.offline")
                            Button("Try Again") { offline = false }.foregroundStyle(Color.accentColor).frame(minHeight: 28).accessibilityIdentifier("volume.retry")
                        }
                    } else {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Looking for \(wanted.name)…").foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 44)
                        .accessibilityElement(children: .combine)
                    }
                }
                .readerCards()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("volume.list")
            .navigationTitle(wanted.name)
            .navigationBarTitleDisplayMode(.inline)
            .themedBackground()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("volume.done") } }
        }
        .toolSheet(half: false)
        .task(id: offline) { if hits == nil, !offline { await look() } }
        .sheet(item: $shown) { book in
            DiscoverBookSheet(book: book, open: open).environment(app)
        }
    }

    private func choices(_ books: [DiscoverBook]) -> some View {
        Section {
            ForEach(books, id: \.hardcoverId) { book in
                Button { shown = book } label: {
                    HStack(spacing: 12) {
                        Color.clear.frame(width: 44, height: 66)
                            .overlay { CoverImage(url: book.cover, title: book.title) }
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        label(book, book.title)
                    }
                }
                .accessibilityIdentifier("volume.book.\(book.hardcoverId)")
            }
        } header: {
            Text("Which One Is It?").textCase(nil)
        } footer: {
            Text(explanation)
        }
    }

    private var nothing: some View {
        Section {
            Text(wanted.known ? "\(wanted.name) wasn't found by its author." : "No other book was found. There may be no Book \(wanted.number) yet.")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("volume.none")
        }
    }

    private var explanation: String {
        var books = "Books"
        if let author = wanted.author { books += " by " + author }
        return books + " that aren't in your library. Nothing downloads until you've chosen a copy."
    }

    private func label(_ book: DiscoverBook, _ title: String) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Color.primary)
                // Asked for already: how far that is.
                if let line = app.shelves.request(for: book).map(GetLogic.headline) ?? book.year.map(String.init) {
                    Text(line).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func look() async {
        if asksPool, let book = SeriesLogic.certain(await pool(), for: wanted, owned: app.publications) {
            // Back to the list from there, it is the others that are asked for.
            (asksPool, sure) = (false, book)
            return
        }
        guard !Task.isCancelled else { return }
        var found: [HardcoverHit] = []
        do {
            for question in wanted.questions { found += try await app.api.hardcoverBooks(question) }
            hits = found
        } catch {
            guard !Task.isCancelled else { return }
            // A server without Hardcover still finds copies by name.
            if (error as? APIError)?.isOffline ?? true { offline = true } else { hits = found }
        }
    }
}

extension NextVolumeSheet {
    /// Everything the server has in mind, as far as it gives it.
    private func pool() async -> [DiscoverBook] {
        var all: [DiscoverBook] = []
        while all.count < 1000, let more = try? await app.api.catalogBooks(offset: all.count) {
            all += more
            if more.count < 200 { break }
        }
        return all
    }
}

extension DiscoverBook: Identifiable {
    var id: String { "\(hardcoverId)|\(title)" }
}
