import SwiftUI

/// A book's highlights in its Contents, beside the chapters, as Apple's Books has them.
struct BookHighlights {
    let book: String
    /// The book's resources from the first page on.
    let resources: [PublicationResource]
    var sections: [String] { resources.map(\.id) }
    let open: (PublicationLocator) -> Void
    let remove: (WordbankEntry) -> Void
}

struct HighlightsSwitch: View {
    @Binding var on: Bool

    var body: some View {
        Picker("Shows", selection: $on) {
            Text("Chapters").tag(false)
            Text("Highlights").tag(true)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal).padding(.vertical, 8)
        .accessibilityIdentifier("contents.kind")
    }
}

struct HighlightsInBook: View {
    @Environment(AppModel.self) private var app
    let highlights: BookHighlights
    let contents: [(title: String, resource: String?)]
    @State private var noting: WordbankEntry?

    var body: some View {
        let placed = SavedPassages.placed(app.wordbank.highlights(in: highlights.book), in: highlights.resources)
        let list = SavedPassages.inOrder(placed, sections: highlights.sections)
        // Once for all of the rows.
        let names: [String: String] = SavedPassages.chapters(sections: highlights.sections, contents: contents)
        let sections = Set<String>(highlights.sections)
        List(list) { entry in
            let here: Bool = isHere(entry, in: sections)
            let line: String? = here ? names[entry.resourceId ?? ""] : "Its page isn't in this copy of the book any more."
            Button { open(entry) } label: { PassageRow(entry: entry, line: line) }
            .buttonStyle(.plain)
            .disabled(!here)
            .swipeActions {
                Button(role: .destructive) { highlights.remove(entry) } label: { Label("Delete", systemImage: "trash") }
            }
            .contextMenu {
                SavedMenu(entry: entry, open: here ? { open(entry) } : nil, note: { noting = entry }, delete: { highlights.remove(entry) })
            }
            .accessibilityIdentifier("contents.highlight.\(entry.word)")
            .readerCards()
        }
        .sheet(item: $noting) { entry in
            HighlightSheet(entry: entry, remove: { highlights.remove(entry) }, writes: true).environment(app)
        }
        .task { await app.savedSync.sync() }
        .overlay {
            if list.isEmpty {
                ContentUnavailableView("No Highlights", systemImage: "highlighter", description: Text("Select words on a page and choose Highlight."))
                    .accessibilityIdentifier("contents.highlights.none")
            }
        }
    }

    /// Whether its section is in this copy of the book.
    private func isHere(_ entry: WordbankEntry, in sections: Set<String>) -> Bool {
        guard !sections.isEmpty else { return true }
        guard let resource = entry.resourceId else { return false }
        return sections.contains(resource)
    }

    private func open(_ entry: WordbankEntry) {
        guard let resource = entry.resourceId else { return }
        let book = app.publications.first { $0.id == highlights.book }
        highlights.open(PublicationLocator(revisionId: book?.activeRevisionId ?? "", resourceId: resource,
                                           progression: entry.progression, highlight: entry.quoteHighlight))
    }
}

/// A highlight in a list: its words, and a line on where they stand.
struct PassageRow: View {
    let entry: WordbankEntry
    var line: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("“\(entry.word)”").foregroundStyle(.primary).lineLimit(4)
            if let note = entry.note {
                Label(note, systemImage: "note.text").font(.footnote).foregroundStyle(.primary).lineLimit(3)
            }
            if let line { Text(line).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// What a long press on something saved offers.
struct SavedMenu: View {
    @Environment(AppModel.self) private var app
    let entry: WordbankEntry
    /// Nil where there is no page to go to.
    let open: (() -> Void)?
    /// Only a highlight has a note.
    var note: (() -> Void)? = nil
    let delete: () -> Void

    var body: some View {
        if let open { Button(action: open) { Label("Go to Page", systemImage: "book") } }
        ShareLink(item: SavedPassages.shared(entry, author: app.author(of: entry))) { Label("Share", systemImage: "square.and.arrow.up") }
        Button { UIPasteboard.general.string = entry.word } label: { Label("Copy", systemImage: "doc.on.doc") }
        if let note { Button(action: note) { Label(entry.note == nil ? "Add Note" : "Edit Note", systemImage: "note.text") } }
        Divider()
        Button(role: .destructive, action: delete) { Label("Delete", systemImage: "trash") }
    }
}

/// One highlight: its words, the reader's note on them, and what can be done with it.
struct HighlightSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let entry: WordbankEntry
    let remove: () -> Void
    /// Opened to write the note.
    var writes = false
    @State private var note = ""
    /// As it was when the sheet opened: only a note written here is kept, not one another device has changed since.
    @State private var before = ""
    @State private var shown = false
    @State private var copied = false
    @State private var author: String?
    @FocusState private var writing: Bool

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section { Text("“\(entry.word)”").font(.title3).textSelection(.enabled) }
                    Section("Note") {
                        TextField("Add a Note", text: $note, axis: .vertical)
                            .lineLimit(2...10)
                            .focused($writing)
                            .accessibilityIdentifier("highlight.note")
                    }
                    Section {
                        ShareLink(item: SavedPassages.shared(entry, author: author)) { Label("Share", systemImage: "square.and.arrow.up") }
                            .accessibilityIdentifier("highlight.share")
                        Button { UIPasteboard.general.string = entry.word; copied = true } label: {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .sensoryFeedback(.success, trigger: copied)
                        .accessibilityIdentifier("highlight.copy")
                        Button(role: .destructive) { remove(); dismiss() } label: { Label("Remove Highlight", systemImage: "trash") }
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("highlight.remove")
                    }
                }
                .readerCards()
            }
            .navigationTitle("Highlight")
            .themedBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("highlight.done") } }
        }
        .smallSheet()
        .onAppear {
            guard !shown else { return }
            before = entry.note ?? ""
            note = before
            shown = true
            author = app.author(of: entry)
            if writes { writing = true }
        }
        // However it is closed, and before iOS may close the app.
        .onDisappear(perform: keep)
        .onChange(of: phase) { _, now in if now != .active { keep() } }
    }

    private func keep() {
        guard shown, note != before else { return }
        app.wordbank.setNote(note, on: entry.id, over: before)
        before = note
    }
}

extension AppModel {
    /// Who wrote what an entry is from, as far as this device knows.
    func author(of entry: WordbankEntry) -> String? {
        if let id = entry.publicationId { return publications.first { $0.id == id }?.author }
        guard let novel = entry.chapter?.novelId else { return nil }
        if let page = novelPages[novel] { return page.detail?.author }
        // Not `novelEntry`, which reads the whole chapter list with it.
        return store.read(NovelDetail.self, key: "novel:\(novel)")?.author
    }
}
