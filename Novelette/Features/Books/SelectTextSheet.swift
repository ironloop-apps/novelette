import SwiftUI

/// Words opened so that part of them can be selected, to copy or look up: what a "Select Text" item
/// in the hold menu leads to, as in Messages. In the page's colours when a reader presents it.
struct SelectTextSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.readerSurface) private var surface
    let text: String

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .font(.body)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .accessibilityIdentifier("select.text")
            }
            .background { if let surface { surface.ignoresSafeArea() } }
            .navigationTitle("Select Text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("select.done") }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(surface ?? Color(.systemBackground))
        .preferredColorScheme(scheme)
    }
}
