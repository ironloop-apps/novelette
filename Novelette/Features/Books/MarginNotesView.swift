import SwiftUI

// The notes in a book's margin. The page draws the marks (see paintNotes in the page's script); a
// tap on one opens the note beside it on iPad and in a low sheet on iPhone. What is kept and when
// more is asked for is decided in Core/MarginNotes.swift.

/// A note opened from its mark.
struct OpenNote: Identifiable, Equatable {
    var note: MarginNote
    /// The mark, and the words it belongs to, on the screen.
    var mark: CGRect?
    var words: CGRect?
    var id: String { note.id }
}

/// One open book's notes: from this device at once, the rest as reading goes on.
@MainActor
final class MarginNotesSession {
    private let bookId: String
    private let api: APIClient
    private let store: OfflineStore
    private var shelf: MarginNoteShelf?
    private var hidden: Set<String>
    private var reach = MarginNoteReach()
    private var asking = false

    init(bookId: String, api: APIClient, store: OfflineStore) {
        self.bookId = bookId
        self.api = api
        self.store = store
        shelf = store.read(MarginNoteShelf.self, key: Self.key(bookId))
        hidden = Set((store.read([String: [String]].self, key: Self.hiddenKey) ?? [:])[bookId] ?? [])
    }

    nonisolated private static func key(_ id: String) -> String { "margin-notes:\(id)" }
    nonisolated private static let hiddenKey = "margin-hidden"

    func notes(in position: Int) -> [MarginNote] { (shelf?.notes ?? []).filter { $0.position == position && !hidden.contains($0.id) } }
    func note(_ id: String) -> MarginNote? { shelf?.notes.first { $0.id == id } }

    /// Reading has come to here. True when there is something new to draw.
    func reach(position: Int, progression: Double, length: Int?) async -> Bool {
        guard !asking else { return false }
        let ask = reach.next(position: position, progression: progression, length: length)
        guard ask != .nothing else { return false }
        asking = true
        defer { asking = false }
        let section: Int? = if case .section(let n) = ask { n } else { nil }
        guard let fresh = try? await api.marginNotes(bookId, position: section) else {
            reach.missed()
            return false
        }
        let before = shelf?.notes ?? []
        var now = shelf ?? MarginNoteShelf()
        now.take(fresh, position: section)
        guard now.notes != before else { return false }
        shelf = now
        store.write(now, key: Self.key(bookId))
        return true
    }

    func hide(_ note: MarginNote) {
        hidden.insert(note.id)
        var all = store.read([String: [String]].self, key: Self.hiddenKey) ?? [:]
        all[bookId] = hidden.sorted()
        store.write(all, key: Self.hiddenKey)
    }

    /// Switched off and on again: what was hidden is wanted after all.
    func showAll() { hidden = Set((store.read([String: [String]].self, key: Self.hiddenKey) ?? [:])[bookId] ?? []) }

    nonisolated static func showHidden(in store: OfflineStore) { store.write([String: [String]](), key: hiddenKey) }

    /// With the book's download, so they are there without a connection.
    nonisolated static func keep(_ id: String, api: APIClient, store: OfflineStore) async {
        guard let notes = try? await api.marginNotes(id) else { return }
        var shelf = MarginNoteShelf()
        shelf.take(notes)
        store.write(shelf, key: key(id))
    }
}

/// The note itself.
struct MarginNoteCard: View {
    let open: OpenNote
    let label: (Int) -> String?
    let popover: Bool
    let jump: (PublicationLocator?, Int?) -> Void
    let hide: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var height: CGFloat = 200

    var body: some View {
        let note = open.note
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(note.title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    Text(note.anchor).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader).accessibilityIdentifier("note.anchor")
                }
                .padding(.trailing, popover ? 0 : 40)
                Text(note.text).font(.body).lineSpacing(3).textSelection(.enabled).accessibilityIdentifier("note.text")
                if let earlier = note.earlier { place(earlier) }
                HStack(alignment: .firstTextBaseline) {
                    Text(RecapLogic.modelName(note.model).map { "Written by AI · \($0)" } ?? "Written by AI").font(.caption2).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(action: hide) { Text("Hide This Note").font(.subheadline).frame(minHeight: 44).contentShape(Rectangle()) }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("note.hide")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 6)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("note.card")
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: popover ? 330 : nil, height: popover ? min(height, 480) : nil)
        .overlay(alignment: .topTrailing) {
            if !popover { CardCloseButton(id: "note.close") { dismiss() }.padding(.top, 10).padding(.trailing, 10) }
        }
    }

    /// Where it was met before, with the way there.
    private func place(_ earlier: MarginNote.Earlier) -> some View {
        Button {
            jump(earlier.resourceId.map { PublicationLocator(revisionId: "", resourceId: $0, progression: 0, highlight: earlier.quote) }, earlier.position)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if let section = earlier.section ?? label(earlier.position) {
                        Text(section).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    if let quote = earlier.quote { Text("“\(quote)”").font(.subheadline).lineLimit(4) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .foregroundStyle(Color.primary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the page. Your place is kept.")
        .accessibilityIdentifier("note.earlier")
    }
}

/// Beside the mark, on iPad. It hangs from a layer of its own: the page has a popover already.
struct NotePopover<Card: View>: ViewModifier {
    let model: BookReaderModel
    let wide: Bool
    let card: (OpenNote, BookReaderModel) -> Card

    func body(content: Content) -> some View {
        content.background {
            Color.clear.popover(item: Binding(get: { wide ? model.openedNote : nil }, set: { model.openedNote = $0 }), attachmentAnchor: anchor) { open in
                card(open, model)
            }
        }
    }

    private var anchor: PopoverAttachmentAnchor {
        guard let mark = model.openedNote?.mark else { return .point(.center) }
        return .rect(.rect(mark.insetBy(dx: -4, dy: -4)))
    }
}

/// In a low sheet, on iPhone; and what follows a note's closing, on both.
struct NoteSheet<Card: View>: ViewModifier {
    let model: BookReaderModel?
    let wide: Bool
    let height: CGFloat
    /// Margin notes are switched on.
    let on: Bool
    let card: (OpenNote, BookReaderModel) -> Card

    func body(content: Content) -> some View {
        content
            .onChange(of: model?.openedNote == nil) { _, gone in if gone { model?.run("unmarkSelection()") } }
            .onChange(of: on) { _, on in
                if on { model?.margin?.showAll() }
                model?.notesChanged()
            }
            .sheet(item: Binding(get: { wide ? nil : model?.openedNote }, set: { model?.openedNote = $0 }), onDismiss: { model?.presentPending() }) { open in
                if let model {
                    card(open, model)
                        .presentationDetents([.height(height), .large])
                        .presentationDragIndicator(.visible)
                }
            }
    }
}
