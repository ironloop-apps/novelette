import SwiftUI

/// Words and highlights saved while reading, under the book or novel each is from.
struct WordbankView: View {
    /// The same name in Settings, in an iPad's sidebar and on the page.
    static let title = "Highlights & Words"
    @Environment(AppModel.self) private var app
    @State private var kind = WordbankEntry.Kind.word
    @State private var query = ""
    @State private var searchOpen = false
    @State private var confirmClear = false
    @State private var practising = false
    @State private var noting: WordbankEntry?
    /// How far the list goes on under what stands at its sides: Settings' own list lies over it, or a phone's
    /// camera. A margin that is set counts from the list's edge, not from where it can be seen.
    @State private var covered = EdgeInsets()

    private var list: [WordbankEntry] { kind == .word ? app.wordbank.words : app.wordbank.passages }

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let found = SavedPassages.search(query, in: list)
        Form {
            Group {
            // Also with no words here: ones saved on another device can be practised on this one.
            if kind == .word, query.isEmpty, app.ai.on(.wordPractice), !list.isEmpty || app.practice.state.total > 0 {
                Section {
                    Button { practising = true } label: { WordPracticeRow().contentShape(Rectangle()) }
                        .accessibilityIdentifier("wordbank.practice")
                }
            }
            if list.isEmpty {
                Section {
                Text(kind == .passage ? "Passages you highlight in books appear here."
                     // Practice has every word on the server, this list those saved here.
                     : app.practice.state.total > 0 && app.ai.on(.wordPractice) ? "No words saved on this device yet. Practice has the ones you saved on others."
                     : "Words you save from the dictionary appear here.")
                    .foregroundStyle(.secondary)
                }
            }
            ForEach(SavedPassages.groups(found)) { group in
                Section {
                    ForEach(group.entries) { item($0) }
                } header: {
                    Text(group.title ?? "Looked Up").textCase(nil).accessibilityIdentifier("wordbank.group")
                }
            }
            }
            .modifier(SectionEdges(margin: margin, covered: covered))
        }
        .onGeometryChange(for: EdgeInsets.self) {
            EdgeInsets(top: 0, leading: $0.safeAreaInsets.leading, bottom: 0, trailing: $0.safeAreaInsets.trailing)
        } action: { covered = $0 }
        .overlay { if found.isEmpty, !list.isEmpty { ContentUnavailableView.search(text: query) } }
        .task {
            // New words go up first, so they are among the ones to practise.
            await app.wordbankSync.sync()
            if app.ai.on(.wordPractice) { await app.practice.sync() }
        }
        .sheet(isPresented: $practising) { WordPracticeView().environment(app).smallSheet([.large]) }
        .sheet(item: $noting) { entry in
            HighlightSheet(entry: entry, remove: { app.wordbank.delete(entry.id) }, writes: true).environment(app)
        }
        .topBar {
            Picker("Kind", selection: $kind) {
                Text("Words").tag(WordbankEntry.Kind.word)
                Text("Highlights").tag(WordbankEntry.Kind.passage)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, margin).padding(.vertical, 8)
            .accessibilityIdentifier("wordbank.kind")
        }
        .buttonStyle(.plain)
        .searchable(text: $query, isPresented: $searchOpen, prompt: "Words, Titles")
        .searchedByKey("Search \(Self.title)", open: $searchOpen)
        .navigationTitle(Self.title)
        .themedBackground()
        // On an iPad as every other page: a small title would lie under the tabs on its side.
        .navigationBarTitleDisplayMode(app.isPad ? .large : .inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { menu } }
    }

    /// Where the title starts. The rows are told: under the bar with the two kinds they would start
    /// left of it beside a sidebar, and right of the bar's on an iPhone.
    private var margin: CGFloat { app.isPad && sizeClass == .compact ? 16 : 20 }

    private struct SectionEdges: ViewModifier {
        let margin: CGFloat
        let covered: EdgeInsets
        func body(content: Content) -> some View {
            if #available(iOS 26, *) {
                content.listSectionMargins(.leading, covered.leading + margin).listSectionMargins(.trailing, covered.trailing + margin)
            } else { content }
        }
    }

    /// Everything of the kind on show, whatever is searched for.
    private var menu: some View {
        Menu {
            Button {
                UIPasteboard.general.string = kind == .word ? Wordbank.tsv(list) : Wordbank.quotes(list)
                app.say(kind == .word ? "Copied. Paste into a text file and import it in Anki as two fields." : "Highlights copied as plain text.")
            } label: { Label(kind == .word ? "Copy for Anki (TSV)" : "Copy Quotes", systemImage: "doc.on.doc") }
            ShareLink(item: kind == .word ? Wordbank.tsv(list) : Wordbank.quotes(list)) { Label("Share", systemImage: "square.and.arrow.up") }
            Button(role: .destructive) { confirmClear = true } label: { Label("Clear", systemImage: "trash") }
        } label: { Image(systemName: "ellipsis.circle") }
        .disabled(list.isEmpty)
        // Anchored to its button, so on iPad it points at it.
        .confirmationDialog("Clear all \(kind == .word ? "words" : "highlights")?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { app.wordbank.clear(kind: kind) }
        } message: {
            if !app.savedSync.unavailable { Text("They go from your other devices too.") }
        }
    }

    private func item(_ entry: WordbankEntry) -> some View {
        Group {
            // A word opens its page (with its AI explanation); a highlight goes back to where it stands.
            if entry.kind == .word {
                NavigationLink { WordDetailView(entry: entry) } label: { word(entry) }
            } else if entry.opens {
                Button { open(entry) } label: { PassageRow(entry: entry, line: entry.chapter?.title) }
            } else {
                PassageRow(entry: entry, line: SavedPassages.lostNotice(entry))
                    .accessibilityElement(children: .combine)
            }
        }
        .swipeActions {
            Button(role: .destructive) { app.wordbank.delete(entry.id) } label: { Label("Delete", systemImage: "trash") }
        }
        .contextMenu {
            SavedMenu(entry: entry, open: entry.opens ? { open(entry) } : nil, note: entry.kind == .passage ? { noting = entry } : nil,
                      delete: { app.wordbank.delete(entry.id) })
        }
        .accessibilityIdentifier("wordbank.entry.\(entry.word)")
    }

    /// The word, then its AI meaning when one is written, else its sentence.
    private func word(_ entry: WordbankEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.word).font(.headline).foregroundStyle(.primary).lineLimit(1)
                if let lemma = entry.lemma, lemma.lowercased() != entry.word.lowercased() {
                    Text(lemma).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let meaning = meaning(entry) {
                Text(WordDetailView.markdown(meaning)).font(.subheadline).foregroundStyle(.primary).lineLimit(2)
            }
            if !entry.sentence.isEmpty, entry.sentence.caseInsensitiveCompare(entry.word) != .orderedSame {
                Text(entry.sentence).font(.footnote).foregroundStyle(.secondary).lineLimit(meaning(entry) == nil ? 3 : 2)
            }
        }
    }

    /// The word's AI meaning in its sentence, once written.
    private func meaning(_ entry: WordbankEntry) -> String? {
        guard app.ai.on(.words), case .ready(let e) = app.wordbankSync.display(entry.id) else { return nil }
        let text = e.meaning?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    private func open(_ entry: WordbankEntry) {
        Task {
            if await !app.open(saved: entry) { app.say("The book could not be reached. Try again when you are online.") }
        }
    }
}

extension AppModel {
    /// Opens the page an entry was saved on, only to look at: the place being read stays. False: the
    /// book couldn't be reached.
    func open(saved entry: WordbankEntry) async -> Bool {
        switch SavedPassages.place(entry) {
        case .chapter(let spot):
            read(novel: spot.novelId, title: entry.publicationTitle ?? "", chapter: spot.chapterId, passage: spot.offset)
        case .book(let id, let resource):
            // Offline, the shelf's copy of the book is enough to open it (a downloaded copy is used).
            var book = try? await api.publication(id)
            if book == nil { book = publications.first { $0.id == id } }
            guard let book else { return false }
            open(book: book, at: PublicationLocator(revisionId: book.activeRevisionId, resourceId: resource, href: entry.href,
                                                    progression: entry.progression, highlight: entry.quoteHighlight), visit: true)
        case .lost, .nowhere: return false
        }
        return true
    }
}
