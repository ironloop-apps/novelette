import SwiftUI

/// A book's highlights in its Contents, beside the chapters, as Apple's Books has them.
struct BookHighlights {
    let book: String
    /// The book's resources from the first page on.
    let sections: [String]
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

    var body: some View {
        let list = SavedPassages.inOrder(app.wordbank.highlights(in: highlights.book), sections: highlights.sections)
        List(list) { entry in
            let here = highlights.sections.isEmpty || entry.resourceId.map { highlights.sections.contains($0) } == true
            Button { open(entry) } label: {
                PassageRow(entry: entry, line: here ? SavedPassages.chapter(of: entry.resourceId, sections: highlights.sections, contents: contents)
                           : "Its page isn't in this copy of the book any more.")
            }
            .buttonStyle(.plain)
            .disabled(!here)
            .swipeActions {
                Button(role: .destructive) { highlights.remove(entry) } label: { Label("Delete", systemImage: "trash") }
            }
            .accessibilityIdentifier("contents.highlight.\(entry.word)")
            .readerCards()
        }
        .overlay {
            if list.isEmpty {
                ContentUnavailableView("No Highlights", systemImage: "highlighter", description: Text("Select words on a page and choose Highlight."))
                    .accessibilityIdentifier("contents.highlights.none")
            }
        }
    }

    private func open(_ entry: WordbankEntry) {
        guard let resource = entry.resourceId else { return }
        highlights.open(PublicationLocator(revisionId: app.publications.first { $0.id == highlights.book }?.activeRevisionId ?? "", resourceId: resource,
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
            if let line { Text(line).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .contentShape(Rectangle())
    }
}
