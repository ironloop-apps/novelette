import SwiftUI
import UIKit

/// Words opened so that part of them can be selected, to copy or look up: what a "Select Text" item
/// in the hold menu leads to, as in Messages. In the page's colours when a reader presents it.
struct SelectTextSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.readerSurface) private var surface
    let text: String

    var body: some View {
        NavigationStack {
            SelectableWords(text: text)
                .ignoresSafeArea(edges: .bottom)
                .background { if let surface { surface.ignoresSafeArea() } }
                .navigationTitle("Select Text")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("select.done") }
                }
        }
        .toolSheet()
        .presentationDragIndicator(.visible)
        .presentationBackground(surface ?? Color(.systemBackground))
        .preferredColorScheme(scheme)
    }
}

/// The system's own text view: SwiftUI's selectable text only copies all of it, without handles,
/// Look Up or Translate.
private struct SelectableWords: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        view.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 24, right: 12)
        view.adjustsFontForContentSizeCategory = true
        view.accessibilityIdentifier = "select.text"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        guard view.text != text else { return }
        let lines = NSMutableParagraphStyle()
        lines.lineSpacing = 3
        view.attributedText = NSAttributedString(string: text, attributes: [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label, .paragraphStyle: lines])
    }
}
