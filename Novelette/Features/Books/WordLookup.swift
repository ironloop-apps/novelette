import SwiftUI
import UIKit

// A word held or selected on a page: its definition, in the readers' own menu and card.

struct WordLookupSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let selection: BookSelection
    var model: BookReaderModel? = nil
    /// Looked up in a web novel: its title, kept with the word.
    var novel: String? = nil
    /// Beside the words, on iPad: as large as it needs to be, and no bar.
    var popover = false
    @State private var height: CGFloat = 200
    @State private var inSystem = false
    @State private var result: LookupResult?
    @State private var resolved = false
    @State private var copied = false
    @State private var saved = false

    private static let posLabel = ["noun": "noun", "verb": "verb", "adjective": "adj.", "adverb": "adv."]

    private var text: String { selection.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Group {
            if popover {
                ScrollView {
                    card.padding(20).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: 380, height: min(height, 520))
                .closesByDrag()
            } else {
                NavigationStack {
                    ScrollView { card.padding() }
                        .navigationTitle("Definition")
                        .themedBackground()
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("lookup.done") } }
                }
                .smallSheet()
            }
        }
        .onAppear {
            result = app.dictionaries.lookup(text)
            resolved = true
            saved = app.wordbank.contains(word: text, publication: model?.book.id, novel: selection.spot?.novelId)
        }
        .onDisappear { WordSpeaker.shared.stop() }
        .sheet(isPresented: $inSystem) { SystemDictionary(term: text).ignoresSafeArea() }
    }

    private var card: some View {
        let passage = resolved && result == nil
        return VStack(alignment: .leading, spacing: 14) {
            if passage {
                Text(text).font(.title3)
                if text.contains(where: \.isWhitespace) {
                    Text("Select a single word to look it up.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("lookup.phrase")
                } else {
                    Text(app.dictionaries.hasDictionary ? "No entry for this word." : "No dictionary installed. Add one in Settings → Dictionaries.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("lookup.empty")
                }
            } else if let result {
                Text(result.matched).font(.largeTitle.weight(.semibold)).accessibilityIdentifier("lookup.word")
                HStack(spacing: 8) {
                    if let ipa = result.ipa { Text("/\(ipa)/").foregroundStyle(.secondary) }
                    if result.matched.lowercased() != result.query.lowercased() {
                        Text("from “\(text)”").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                ForEach(Array(result.senses.enumerated()), id: \.offset) { _, sense in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(Self.posLabel[sense.pos] ?? sense.pos).font(.footnote.italic()).foregroundStyle(Color.accentColor)
                            .frame(minWidth: 38, alignment: .leading)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(sense.gloss)
                            if !sense.synonyms.isEmpty {
                                Text(sense.synonyms.joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                action("Speak", "speaker.wave.2") { WordSpeaker.shared.speak(text.isEmpty ? (result?.matched ?? "") : text) }
                action(copied ? "Copied" : "Copy", copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = passage ? text : (result?.matched ?? text)
                    copied = true
                }
                .sensoryFeedback(.success, trigger: copied) { _, new in new }
                ShareLink(item: text) { face("Share", "square.and.arrow.up") }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("lookup.share")
                action(saved ? "Saved" : "Save", saved ? "bookmark.fill" : "bookmark") {
                    guard !saved else { return }
                    if let result, let model { model.saveWord(result, from: selection) }
                    else if let model { model.saveHighlight(selection) }
                    else {
                        app.wordbank.add(WordbankEntry(kind: result == nil ? .passage : .word, word: text, lemma: result?.matched,
                                                       sentence: selection.sentence, publicationTitle: novel, createdAt: Date(), chapter: selection.spot))
                    }
                    saved = true
                }
                .sensoryFeedback(.success, trigger: saved) { old, new in !old && new }
                .disabled(saved)
            }
            .padding(.top, 6)
            // The menu's own Look Up opened it; the menu has one way to a definition now, in a narrow window too.
            if EditMenu.onlyOurs {
                Button { inSystem = true } label: {
                    Label("Look Up in the iPad's Dictionary", systemImage: "magnifyingglass").font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("lookup.system")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func face(_ label: String, _ icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.title3)
            Text(label).font(.caption.weight(.semibold))
        }
        .frame(maxWidth: .infinity).padding(.vertical, 10)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .glassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous), interactive: true, fallback: .thin)
    }

    private func action(_ label: String, _ icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { face(label, icon) }
        .buttonStyle(.plain)
        .accessibilityIdentifier("lookup.\(label.lowercased())")
    }
}

/// The system's definitions, where Look Up in the menu led.
private struct SystemDictionary: UIViewControllerRepresentable {
    let term: String
    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController { UIReferenceLibraryViewController(term: term) }
    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}

/// The definition beside its words, on iPad. It hangs from a layer of its own: a view has one popover.
struct LookupPopover: ViewModifier {
    @Binding var words: BookSelection?
    let wide: Bool
    let palette: ReaderPalette
    var model: BookReaderModel? = nil
    var novel: String? = nil

    func body(content: Content) -> some View {
        content.background {
            Color.clear.popover(item: Binding(get: { wide ? words : nil }, set: { words = $0 }), attachmentAnchor: anchor) { selection in
                WordLookupSheet(selection: selection, model: model, novel: novel, popover: true)
                    .readerPanelScheme(palette)
                    .readerSheetSurface(palette)
            }
        }
    }

    private var anchor: PopoverAttachmentAnchor {
        guard let at = words?.rect else { return .point(.center) }
        return .rect(.rect(at.insetBy(dx: 0, dy: -2)))
    }
}

/// iPad: the menu over selected words leads to one definition, ours; the system's Look Up is a button on it.
/// Copy, Translate, Share and the rest stay.
@MainActor
enum EditMenu {
    static var onlyOurs: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    static func withoutLookUp(_ elements: [UIMenuElement]) -> [UIMenuElement] {
        elements.compactMap { element -> UIMenuElement? in
            if let menu = element as? UIMenu { return menu.replacingChildren(withoutLookUp(menu.children)) }
            let command = (element as? UICommand).map { NSStringFromSelector($0.action) }
            return element.title == "Look Up" || command == "_define:" ? nil : element
        }
    }
}
